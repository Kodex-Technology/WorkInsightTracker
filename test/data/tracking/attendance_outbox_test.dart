import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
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
  String? activityJson,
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
  activityJson: activityJson,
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

  test(
    'snapshots survive gaps and in-flight syncs and changes become pending',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = AttendanceOutboxRepository(db);
      final start = DateTime.utc(2026, 1, 1);
      final end = start.add(const Duration(seconds: 10));
      const first = '[{"appName":"A"}]';
      const second = '[{"appName":"B"}]';
      await saveSection(
        repo,
        id: 's',
        startedAt: start,
        lastTo: end,
        activityJson: first,
      );
      await repo.markSynced('s', end, activityJson: const Value(first));
      expect((await repo.getSection('s'))!.status, 'synced');
      await saveSection(
        repo,
        id: 's',
        startedAt: start,
        lastTo: end,
        activityJson: second,
      );
      expect((await repo.getSection('s'))!.status, 'pending');
      await repo.markSynced('s', end, activityJson: const Value(first));
      expect((await repo.getSection('s'))!.status, 'pending');
      await saveSection(
        repo,
        id: 's',
        startedAt: start,
        lastTo: end.add(const Duration(seconds: 5)),
        pausedMs: 5800,
      );
      expect((await repo.getSection('s'))!.activityJson, second);
      await saveSection(
        repo,
        id: 's',
        startedAt: start,
        lastTo: end.add(const Duration(seconds: 5)),
        pausedMs: 5800,
        activityJson: '[]',
      );
      expect((await repo.getSection('s'))!.activityJson, '[]');
      await db.close();
    },
  );

  test('4xx retries activity once without it; transient statuses do not', () async {
    for (final status in [422, 401, 429, 503]) {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = AttendanceOutboxRepository(db);
      final sent = <Map<String, dynamic>>[];
      final api = TrackerApiController(
        client: MockClient((request) async {
          sent.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response('{}', sent.length == 1 ? status : 200);
        }),
      );
      final worker = AttendanceOutboxWorker(
        repository: repo,
        api: api,
        currentUser: () => _user,
      );
      final start = DateTime.utc(2026);
      await saveSection(
        repo,
        id: 's',
        startedAt: start,
        lastTo: start.add(const Duration(seconds: 20)),
        activityJson:
            '[{"appName":"A","appId":"a","windowTitle":null,"durationSec":10}]',
      );
      await worker.syncPending();
      expect(sent.first['activity'], [
        {'appName': 'A', 'appId': 'a', 'windowTitle': null, 'durationSec': 10},
      ]);
      expect(sent.length, status == 422 ? 2 : 1);
      if (status == 422) {
        expect(sent.last.containsKey('activity'), isFalse);
        expect((await repo.getSection('s'))!.status, 'synced');
      } else {
        expect((await repo.getSection('s'))!.status, 'pending');
      }
      worker.dispose();
      api.close();
      await db.close();
    }
  });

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

  test('a snapshot changed during the request stays pending', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = AttendanceOutboxRepository(db);
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final api = TrackerApiController(
      client: MockClient((_) {
        started.complete();
        return response.future;
      }),
    );
    final worker = AttendanceOutboxWorker(
      repository: repo,
      api: api,
      currentUser: () => _user,
    );
    final start = DateTime.utc(2026);
    final end = start.add(const Duration(seconds: 20));
    const first =
        '[{"appName":"A","appId":null,"windowTitle":null,"durationSec":10}]';
    const second =
        '[{"appName":"B","appId":null,"windowTitle":null,"durationSec":10}]';
    await saveSection(
      repo,
      id: 's',
      startedAt: start,
      lastTo: end,
      activityJson: first,
    );
    final sync = worker.syncPending();
    await started.future;
    await saveSection(
      repo,
      id: 's',
      startedAt: start,
      lastTo: end,
      activityJson: second,
    );
    response.complete(http.Response('{}', 200));
    await sync;
    expect((await repo.getSection('s'))!.status, 'pending');
    expect((await repo.getSection('s'))!.activityJson, second);
    worker.dispose();
    api.close();
    await db.close();
  });

  test(
    'a stale acknowledgement cannot sync an earlier closing correction',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = AttendanceOutboxRepository(db);
      final start = DateTime.utc(2026);
      final later = start.add(const Duration(seconds: 20));
      final earlier = start.add(const Duration(seconds: 10));
      await saveSection(
        repo,
        id: 's',
        startedAt: start,
        lastTo: later,
        closed: false,
        activityJson: '[]',
      );
      await saveSection(
        repo,
        id: 's',
        startedAt: start,
        lastTo: earlier,
        activityJson: '[]',
      );
      await repo.markSynced('s', later, activityJson: const Value('[]'));
      expect((await repo.getSection('s'))!.status, 'pending');
      await db.close();
    },
  );

  test('pending titles are omitted and merged when policy is off', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = AttendanceOutboxRepository(db);
    Map<String, dynamic>? sent;
    final api = TrackerApiController(
      client: MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('{}', 200);
      }),
    );
    final worker = AttendanceOutboxWorker(
      repository: repo,
      api: api,
      currentUser: () => _user,
      collectWindowTitles: () async => false,
    );
    final start = DateTime.utc(2026);
    await saveSection(
      repo,
      id: 's',
      startedAt: start,
      lastTo: start.add(const Duration(seconds: 20)),
      activityJson: '[{"appName":"A","appId":"a","windowTitle":"one","durationSec":5},{"appName":"A","appId":"a","windowTitle":"two","durationSec":6}]',
    );
    await worker.syncPending();
    expect(sent!['activity'], [
      {'appName': 'A', 'appId': 'a', 'windowTitle': null, 'durationSec': 11},
    ]);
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
