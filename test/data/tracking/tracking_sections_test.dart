import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/core/config/feature_catalog.dart';
import 'package:witrack/core/config/feature_toggles.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/providers.dart';
import 'package:witrack/data/screenshots/screenshot_store.dart';
import 'package:witrack/data/settings/settings_repository.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';
import 'package:witrack/data/tracking/time_totals.dart';
import 'package:witrack/domain/tracking/tracking_state.dart';
import 'package:witrack/features/auth/auth_controller.dart';
import 'package:witrack/features/tracking/tracking_controller.dart';
import 'package:witrack/platform/tracking_engine.dart';

const _user = AuthUser(
  id: 'user',
  email: 'test@example.test',
  displayName: 'Test',
  token: 'test-token',
);

class _MaximumRandom implements Random {
  @override
  bool nextBool() => true;

  @override
  double nextDouble() => 0.999999;

  @override
  int nextInt(int max) => max - 1;
}

List<Map<String, Object?>> _unknownActivity(int seconds) => [
  {
    'appName': 'Unknown',
    'appId': null,
    'windowTitle': null,
    'durationSec': seconds,
  },
];

void _expectAttendanceSequence(
  List<Map<String, dynamic>> requests, {
  required int start,
  required List<int> allowedOffsets,
  bool immediateClose = false,
}) {
  expect(requests, isNotEmpty);
  final id = requests.first['id'];
  expect(id, isA<String>());
  var offsetIndex = 0;
  for (final body in requests) {
    final offset = (body['to'] as int) - start;
    final nextIndex = allowedOffsets.indexOf(offset, offsetIndex);
    expect(
      nextIndex,
      isNonNegative,
      reason: 'Unexpected attendance offset $offset',
    );
    offsetIndex = nextIndex;
    expect(body, {
      'id': id,
      'employmentId': 'user',
      'from': start,
      'to': start + offset,
      'idleMs': 0,
      'pausedMs': 0,
      'note': '',
      'projectId': null,
      if (offset > 0 && !immediateClose) 'activity': _unknownActivity(offset),
    });
  }
}

class _Auth extends AuthController {
  @override
  AuthState build() => const AuthState(user: _user, isLoading: false);
  void logout() => state = const AuthState(isLoading: false);
}

class _Features extends FeatureToggleController {
  @override
  FeatureToggleState build() =>
      const FeatureToggleState({FeatureId.idleNotices: false});
}

class _Settings extends SettingsRepository {
  _Settings(
    super.db, {
    this.autoPause = false,
    this.intervalMinutes = 1,
    this.collectTitles = false,
  });
  final bool autoPause;
  final int intervalMinutes;
  final bool collectTitles;
  TrackingSettings get settings => TrackingSettings(
    screenshotIntervalMinutes: intervalMinutes,
    autoPauseOnIdle: autoPause,
    collectWindowTitles: collectTitles,
  );
  @override
  Future<TrackingSettings> load() async => settings;
  @override
  Future<bool> hasCachedPolicy() async => true;
  @override
  Future<TrackingSettings?> loadRemote({required String token}) async =>
      settings;
  @override
  Future<TrackingSettings> cacheRemote(TrackingSettings remote) async => remote;
}

class _Store extends ScreenshotStore {
  _Store(super.db);
  bool failFailureWrite = false;
  @override
  Future<Uint8List?> readDecrypted(Screenshot row) async =>
      Uint8List.fromList([1, 2, 3]);
  @override
  Future<void> updateUploadStatus({
    required String id,
    required String status,
    String? s3ObjectKey,
    String? s3Url,
    DateTime? uploadedAt,
  }) {
    if (status == 'failed' && failFailureWrite) {
      throw StateError('Test disk failure');
    }
    return super.updateUploadStatus(
      id: id,
      status: status,
      s3ObjectKey: s3ObjectKey,
      s3Url: s3Url,
      uploadedAt: uploadedAt,
    );
  }

  @override
  Future<Screenshot> persistCapture({
    String? userId,
    required String sessionId,
    String? sectionId,
    String? projectId,
    String? taskId,
    required int displayIndex,
    required int width,
    required int height,
    required Uint8List pngBytes,
    bool isTestCapture = false,
    bool persistImage = true,
    DateTime? takenAt,
    Map<String, Object?>? metadata,
  }) => super.persistCapture(
    userId: userId,
    sessionId: sessionId,
    sectionId: sectionId,
    projectId: projectId,
    taskId: taskId,
    displayIndex: displayIndex,
    width: width,
    height: height,
    pngBytes: pngBytes,
    isTestCapture: isTestCapture,
    persistImage: false,
    takenAt: takenAt,
    metadata: metadata,
  );
}

class _Engine implements TrackingEngine {
  _Engine(this.now);
  final DateTime Function() now;
  final statuses = StreamController<TrackingStatusEvent>.broadcast();
  final apps = StreamController<ForegroundAppEvent>.broadcast();
  int captures = 0;
  TrackingStatus status = TrackingStatus.stopped;
  void emit(TrackingStatus next, {int? idleAge}) {
    status = next;
    statuses.add(
      TrackingStatusEvent(
        status: next,
        at: now(),
        secondsSinceLastInput: idleAge,
      ),
    );
  }

  void emitApp(String name, String exe, {String? title}) {
    apps.add(
      ForegroundAppEvent(
        at: now(),
        appName: name,
        exeName: exe,
        windowTitle: title,
      ),
    );
  }

  @override
  Stream<TrackingStatusEvent> get statusEvents => statuses.stream;
  @override
  Stream<ActivitySampleEvent> get activitySamples => const Stream.empty();
  @override
  Stream<ForegroundAppEvent> get foregroundApps => apps.stream;
  @override
  Future<void> start() async => emit(TrackingStatus.tracking);
  @override
  Future<void> pause() async => emit(TrackingStatus.paused);
  @override
  Future<void> resume() async => emit(TrackingStatus.tracking);
  @override
  Future<void> stop() async => emit(TrackingStatus.stopped);
  @override
  Future<TrackingStatus> getStatus() async => status;
  @override
  Future<List<CapturedDisplayImage>> captureDisplays() async {
    captures++;
    return [
      for (var display = 0; display < 2; display++)
        CapturedDisplayImage(
          displayIndex: display,
          width: 1,
          height: 1,
          pngBytes: Uint8List.fromList([1, 2, 3]),
        ),
    ];
  }

  @override
  Future<void> updatePolicies({
    required int idleThresholdSeconds,
    required bool autoPauseOnIdle,
    bool collectWindowTitles = false,
  }) async {}
  @override
  Future<void> dispose() async {
    await statuses.close();
    await apps.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Harness {
  _Harness(
    WidgetTester tester, {
    bool autoPause = false,
    int intervalMinutes = 1,
    bool collectTitles = false,
  }) {
    engine = _Engine(() => now);
    store = _Store(db);
    api = TrackerApiController(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/tracker/attendance')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          attendance.add(body);
          if (blockAttendance != null) return blockAttendance!.future;
          return http.Response('{}', failAttendance ? 503 : 200);
        }
        if (request.url.path.endsWith('/v1/screenshots/meta')) {
          signerRequests++;
          if (uploaderUnauthorized) return http.Response('{}', 401);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'uploadUrl': 'https://storage.example.test/put',
              'downloadUrl': 'https://storage.example.test/view',
              'objectKey': 'users/test/2026-12-03/${body['screenshotId']}.png',
              'requiredHeaders': <String, String>{},
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/tracker/screenshots/metadata')) {
          metadata.add(jsonDecode(request.body) as Map<String, dynamic>);
        }
        return http.Response('{}', 200);
      }),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        authControllerProvider.overrideWith(_Auth.new),
        featureTogglesProvider.overrideWith(_Features.new),
        trackingEngineProvider.overrideWithValue(engine),
        settingsRepositoryProvider.overrideWithValue(
          _Settings(
            db,
            autoPause: autoPause,
            intervalMinutes: intervalMinutes,
            collectTitles: collectTitles,
          ),
        ),
        screenshotStoreProvider.overrideWithValue(store),
        trackerApiControllerProvider.overrideWithValue(api),
        trackingControllerProvider.overrideWith(
          () => TrackingController(now: () => now, random: _MaximumRandom()),
        ),
      ],
    );
    controller = container.read(trackingControllerProvider.notifier);
    addTearDown(() async {
      if (blockAttendance != null && !blockAttendance!.isCompleted) {
        blockAttendance!.complete(http.Response('{}', 200));
      }
      await controller.stop();
      await flush(tester);
      container.dispose();
      await engine.dispose();
      api.close();
      await db.close();
    });
  }
  DateTime now = DateTime.utc(2026, 12, 3, 10);
  final db = AppDatabase(NativeDatabase.memory());
  final attendance = <Map<String, dynamic>>[];
  final metadata = <Map<String, dynamic>>[];
  late final _Engine engine;
  late final _Store store;
  late final TrackerApiController api;
  late final ProviderContainer container;
  late final TrackingController controller;
  bool failAttendance = false;
  bool uploaderUnauthorized = false;
  int signerRequests = 0;
  Completer<http.Response>? blockAttendance;
  Future<void> advance(WidgetTester tester, Duration by) async {
    var remaining = by;
    const tick = Duration(seconds: 1);
    while (remaining > Duration.zero) {
      final step = remaining > tick ? tick : remaining;
      now = now.add(step);
      await tester.pump(step);
      remaining -= step;
    }
    await flush(tester);
  }

  Future<void> flush(WidgetTester tester) async {
    for (var turn = 0; turn < 30; turn++) {
      await tester.pump();
    }
  }

  /// Last request body the backend received for a section.
  Map<String, dynamic> finalBody(String id) =>
      attendance.lastWhere((body) => body['id'] == id);

  Future<void> start(WidgetTester tester) async {
    await flush(tester);
    await controller.start();
    await flush(tester);
  }
}

void main() {
  setUpAll(
    () async => AppEnv.initialize(
      overrides: {
        'APP_ENV': 'development',
        'API_BASE_URL': 'https://php.example.test/api/',
        'S3_SIGNING_API_BASE_URL': 'https://signer.example.test/api/',
        'ENABLE_ATTENDANCE_INTEGRATION': 'true',
      },
      loadFiles: false,
    ),
  );

  testWidgets('foreground activity excludes pause and resumes unchanged app', (
    tester,
  ) async {
    final harness = _Harness(tester);
    await harness.start(tester);
    harness.engine.emitApp('Browser', 'browser.exe', title: 'Private');
    await harness.flush(tester);
    await harness.advance(tester, const Duration(seconds: 10));
    final firstId = harness.attendance.first['id'] as String;
    await harness.controller.pause();
    await harness.flush(tester);
    final closingActivity = harness.finalBody(firstId)['activity'];
    await harness.advance(tester, const Duration(seconds: 30));
    await harness.controller.resume();
    await harness.flush(tester);
    await harness.advance(tester, const Duration(seconds: 10));
    await harness.controller.stop();
    await harness.flush(tester);
    final first = harness.finalBody(firstId);
    expect(first['activity'], closingActivity);
    expect(first['pausedMs'], 30000);
    expect(first['activity'], [
      {
        'appName': 'Browser',
        'appId': 'browser.exe',
        'windowTitle': null,
        'durationSec': 10,
      },
    ]);
    final next = harness.attendance.lastWhere((body) => body['id'] != firstId);
    expect(next['activity'], [
      {
        'appName': 'Browser',
        'appId': 'browser.exe',
        'windowTitle': null,
        'durationSec': 10,
      },
    ]);
  });

  testWidgets(
    '401 pauses uploads, keeps tracking alive, retries after five minutes',
    (tester) async {
      final harness = _Harness(tester)..uploaderUnauthorized = true;
      await harness.start(tester);
      await harness.advance(tester, const Duration(minutes: 1));
      final rejected = harness.signerRequests;
      expect(rejected, greaterThan(0));
      expect(
        harness.container.read(trackingControllerProvider).status,
        TrackingStatus.tracking,
      );
      expect(
        harness.container.read(trackingControllerProvider).errorMessage,
        contains('5 minutes'),
      );
      await harness.advance(tester, const Duration(minutes: 4));
      expect(harness.signerRequests, rejected);
      harness.uploaderUnauthorized = false;
      await harness.advance(tester, const Duration(minutes: 1));
      expect(harness.signerRequests, greaterThan(rejected));
      expect(harness.metadata, isNotEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'foreground visits survive segment rotation and URL titles are omitted',
    (tester) async {
      final harness = _Harness(tester, collectTitles: true);
      await harness.start(tester);
      harness.engine.emitApp('Browser', 'browser.exe', title: 'Work');
      await harness.flush(tester);
      await harness.advance(tester, const Duration(seconds: 40));
      harness.engine.emitApp(
        'Chat',
        'chat.exe',
        title: 'https://example.test/private',
      );
      await harness.flush(tester);
      await harness.advance(tester, const Duration(seconds: 30));
      harness.engine.emitApp('Editor', 'editor.exe', title: 'Draft');
      await harness.flush(tester);
      await harness.advance(tester, const Duration(seconds: 10));
      harness.engine.emitApp('Browser', 'browser.exe', title: 'Work');
      await harness.flush(tester);
      await harness.advance(tester, const Duration(seconds: 10));
      await harness.controller.stop();
      await harness.flush(tester);
      expect(harness.attendance.last['activity'], [
        {
          'appName': 'Browser',
          'appId': 'browser.exe',
          'windowTitle': 'Work',
          'durationSec': 50,
        },
        {
          'appName': 'Chat',
          'appId': 'chat.exe',
          'windowTitle': null,
          'durationSec': 30,
        },
        {
          'appName': 'Editor',
          'appId': 'editor.exe',
          'windowTitle': 'Draft',
          'durationSec': 10,
        },
      ]);
      final events = await harness.db.select(harness.db.sessionEvents).get();
      expect(
        events
            .where((event) => event.type == 'window_title')
            .map((event) => event.payload),
        isNot(contains('https://example.test/private')),
      );
    },
  );

  testWidgets(
    'failure inside 401 persistence handler is swallowed by upload guard',
    (tester) async {
      final harness = _Harness(tester)..uploaderUnauthorized = true;
      harness.store.failFailureWrite = true;
      await harness.start(tester);
      await harness.advance(tester, const Duration(minutes: 1));
      expect(
        harness.container.read(trackingControllerProvider).status,
        TrackingStatus.tracking,
      );
      expect(
        harness.container.read(trackingControllerProvider).errorMessage,
        contains('5 minutes'),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'six active, two paused, three resumed minutes retain linear accounting',
    (tester) async {
      final harness = _Harness(tester);
      await harness.start(tester);
      for (var minute = 0; minute < 6; minute++) {
        await harness.advance(tester, const Duration(minutes: 1));
      }
      await harness.controller.pause();
      await harness.advance(tester, const Duration(minutes: 2));
      await harness.controller.resume();
      for (var minute = 0; minute < 3; minute++) {
        await harness.advance(tester, const Duration(minutes: 1));
      }
      await harness.controller.stop();
      final rows = await harness.db.select(harness.db.trackingSessions).get();
      expect(
        rows.fold<int>(0, (sum, row) => sum + row.activeMs),
        const Duration(minutes: 9).inMilliseconds,
      );
      expect(
        rows.fold<int>(0, (sum, row) => sum + row.pausedMs),
        const Duration(minutes: 2).inMilliseconds,
      );
      final trackedToday = await harness.container
          .read(sessionRepositoryProvider)
          .trackedToday('user', now: harness.now.toLocal());
      expect(trackedToday, const Duration(minutes: 11));
      final first = harness.attendance.first['id'];
      final secondId = harness.attendance.last['id'];
      expect(secondId, isNot(first));
      expect(
        harness.finalBody(first as String),
        containsPair('pausedMs', 120000),
      );
      expect(harness.finalBody(first), containsPair('idleMs', 0));
      expect(
        harness.finalBody(secondId as String),
        containsPair('pausedMs', 0),
      );
      // Dashboard numbers come from the session rows and ignore the outbox.
      expect(trackedToday, const Duration(minutes: 11));
    },
  );

  for (final minutes in [6, 84]) {
    testWidgets(
      '$minutes one-minute segments have linear totals and one live overlay',
      (tester) async {
        final harness = _Harness(tester);
        await harness.start(tester);
        for (var tick = 0; tick < minutes; tick++) {
          await harness.advance(tester, const Duration(minutes: 1));
        }
        await harness.advance(tester, const Duration(seconds: 15));
        final live = harness.container.read(trackingControllerProvider);
        final rows = await harness.db.select(harness.db.trackingSessions).get();
        final tree = buildDayTimeTree(
          localDay: harness.now.toLocal(),
          sessions: rows,
          projects: [],
          tasksByProject: {},
          excludeSessionId: live.sessionId,
        );
        expect(
          tree.day.total + live.segmentElapsed,
          Duration(minutes: minutes, seconds: 15),
        );
        await harness.controller.stop();
        final finished = await harness.db
            .select(harness.db.trackingSessions)
            .get();
        expect(
          finished.fold<int>(
            0,
            (total, row) => total + row.activeMs + row.idleMs + row.pausedMs,
          ),
          Duration(minutes: minutes, seconds: 15).inMilliseconds,
        );
        expect(
          finished.take(minutes).every((row) => row.activeMs == 60000),
          isTrue,
        );
      },
    );
  }

  testWidgets(
    'five intervals share one section across ten captures and metadata',
    (tester) async {
      final harness = _Harness(tester);
      await harness.start(tester);
      final id = harness.attendance.single['id'];
      final start = harness.attendance.single['from'] as int;
      expect(harness.attendance.single['to'], start);
      for (var tick = 0; tick < 5; tick++) {
        await harness.advance(tester, const Duration(minutes: 1));
      }
      final rows = await harness.db.select(harness.db.screenshots).get();
      expect(rows, hasLength(10));
      expect(rows.map((row) => row.sectionId).toSet(), {id});
      expect(rows.map((row) => row.sessionId).toSet(), hasLength(5));
      expect(harness.metadata, hasLength(10));
      expect(harness.metadata.map((body) => body['session_id']).toSet(), {id});
      _expectAttendanceSequence(
        harness.attendance,
        start: start,
        allowedOffsets: [
          0,
          for (var second = 5; second <= 60; second += 5) second,
          for (var minute = 1; minute < 5; minute++) ...[
            for (var second = 1; second <= 56; second += 5)
              minute * 60 + second,
            (minute + 1) * 60,
          ],
        ],
      );
      expect(harness.attendance.last, containsPair('to', start + 300));
    },
  );

  testWidgets(
    'pause closes positive duration; resume excludes gap with new ID',
    (tester) async {
      final harness = _Harness(tester);
      await harness.start(tester);
      await harness.controller.pause();
      await harness.flush(tester);
      final first = harness.attendance.last;
      expect(first['to'] as int, greaterThan(first['from'] as int));
      await harness.advance(tester, const Duration(minutes: 2));
      await harness.controller.captureTestScreenshot();
      expect(harness.engine.captures, 0);
      expect(
        harness.container.read(trackingControllerProvider).nextScreenshotAt,
        isNull,
      );
      await harness.controller.resume();
      await harness.advance(tester, const Duration(minutes: 1));
      final next = harness.attendance.last;
      final extended = harness.finalBody(first['id'] as String);
      expect(next['id'], isNot(first['id']));
      expect(next['from'], extended['to']);
      // Paused at the very start: the section keeps its 1 s minimum.
      expect(extended['to'], (first['from'] as int) + 120);
      expect(extended['pausedMs'], 119000);
      expect(next['pausedMs'], 0);
      expect(next['idleMs'], 0);
      expect(harness.engine.captures, 1);
      await harness.controller.stop();
    },
  );

  testWidgets(
    'idle closes at last input; no idle capture; return opens new ID',
    (tester) async {
      final lines = <String>[];
      await runZoned(
        () async {
          final harness = _Harness(tester);
          await harness.start(tester);
          await harness.advance(tester, const Duration(seconds: 40));
          harness.engine.emit(TrackingStatus.idle, idleAge: 20);
          await harness.flush(tester);
          final first = harness.attendance.last;
          expect(first['to'], (first['from'] as int) + 20);
          await harness.advance(tester, const Duration(minutes: 2));
          await harness.controller.captureTestScreenshot();
          expect(harness.engine.captures, 0);
          expect(
            harness.container.read(trackingControllerProvider).nextScreenshotAt,
            isNull,
          );
          harness.engine.emit(TrackingStatus.tracking);
          await harness.advance(tester, const Duration(minutes: 1));
          expect(harness.attendance.last['id'], isNot(first['id']));
          expect(harness.attendance.last['idleMs'], 0);
          expect(harness.attendance.last['pausedMs'], 0);
          expect(harness.engine.captures, 1);
          await harness.controller.stop();
        },
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => lines.add(line),
        ),
      );
      expect(
        lines.any(
          (line) =>
              line.contains('reason=idle ') &&
              line.contains('endSource=lastInput'),
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'idle clamps to last interval; missing age logs eventTime fallback once',
    (tester) async {
      final lines = <String>[];
      await runZoned(
        () async {
          final harness = _Harness(tester);
          await harness.start(tester);
          await harness.advance(tester, const Duration(minutes: 1));
          final lastIntervalTo = harness.attendance.last['to'];
          await harness.advance(tester, const Duration(seconds: 10));
          harness.engine.emit(TrackingStatus.idle, idleAge: 60);
          await harness.flush(tester);
          expect(harness.attendance.last['to'], lastIntervalTo);
          harness.engine.emit(TrackingStatus.tracking);
          await harness.advance(tester, const Duration(seconds: 30));
          harness.engine.emit(TrackingStatus.idle);
          harness.engine.emit(TrackingStatus.idle);
          await harness.flush(tester);
          expect(
            harness.attendance.last['to'],
            harness.now.millisecondsSinceEpoch ~/ 1000,
          );
          await harness.controller.stop();
        },
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => lines.add(line),
        ),
      );
      expect(
        lines.where((line) => line.contains('endSource=eventTime')),
        hasLength(1),
      );
    },
  );

  for (final reason in ['stop', 'logout', 'exit']) {
    testWidgets('$reason closes section with final positive attendance', (
      tester,
    ) async {
      final harness = _Harness(tester);
      await harness.start(tester);
      await harness.advance(tester, const Duration(seconds: 5));
      if (reason == 'stop') {
        await harness.controller.stop();
      } else if (reason == 'logout') {
        (harness.container.read(authControllerProvider.notifier) as _Auth)
            .logout();
      } else {
        await harness.controller.stopForExit();
      }
      await harness.flush(tester);
      expect(harness.attendance.first, {
        'id': isA<String>(),
        'employmentId': 'user',
        'from': DateTime.utc(2026, 12, 3, 10).millisecondsSinceEpoch ~/ 1000,
        'to': DateTime.utc(2026, 12, 3, 10).millisecondsSinceEpoch ~/ 1000,
        'idleMs': 0,
        'pausedMs': 0,
        'note': '',
        'projectId': null,
      });
      _expectAttendanceSequence(
        harness.attendance,
        start: harness.attendance.first['from'] as int,
        allowedOffsets: [0, 5],
      );
      final row = await harness.container
          .read(attendanceOutboxRepositoryProvider)
          .getSection(harness.attendance.first['id'] as String);
      if (row == null) fail('Expected persisted attendance outbox row.');
      expect(row.closed, isTrue);
      if (reason != 'logout') {
        expect(row.status, 'synced');
        expect(
          harness.attendance.last['to'],
          harness.now.millisecondsSinceEpoch ~/ 1000,
        );
      }
      expect(row.lastTo.toUtc(), harness.now);
    });
  }

  testWidgets(
    'logout while paused stops the run without opening another section',
    (tester) async {
      final harness = _Harness(tester);
      await harness.start(tester);
      await harness.controller.pause();
      await harness.flush(tester);
      (harness.container.read(authControllerProvider.notifier) as _Auth)
          .logout();
      await harness.flush(tester);
      expect(harness.engine.status, TrackingStatus.stopped);
      expect(
        harness.container.read(trackingControllerProvider).status,
        TrackingStatus.stopped,
      );
      final first = harness.attendance.first;
      final start =
          DateTime.utc(2026, 12, 3, 10).millisecondsSinceEpoch ~/ 1000;
      expect(first['from'], start);
      expect(first['to'], start);
      _expectAttendanceSequence(
        harness.attendance,
        start: start,
        allowedOffsets: [0, 1],
        immediateClose: true,
      );
      expect(harness.attendance.last['to'], start + 1);
      final rows = await harness.db.select(harness.db.attendanceOutbox).get();
      expect(rows.single.closed, isTrue);
    },
  );

  testWidgets(
    'failed final close stays pending and retries without blocking pause',
    (tester) async {
      final harness = _Harness(tester);
      await harness.start(tester);
      harness.failAttendance = true;
      await harness.controller.pause();
      await harness.flush(tester);
      expect(harness.engine.status, TrackingStatus.paused);
      final row = await harness.container
          .read(attendanceOutboxRepositoryProvider)
          .getSection(harness.attendance.first['id'] as String);
      expect(row?.closed, isTrue);
      expect(row?.status, 'pending');
      expect(
        harness.container.read(trackingControllerProvider).errorMessage,
        isNull,
      );
    },
  );

  testWidgets('failed open self-heals on interval and never blocks capture', (
    tester,
  ) async {
    final harness = _Harness(tester)..failAttendance = true;
    await harness.start(tester);
    harness.failAttendance = false;
    await harness.advance(tester, const Duration(minutes: 1));
    final start = DateTime.utc(2026, 12, 3, 10).millisecondsSinceEpoch ~/ 1000;
    _expectAttendanceSequence(
      harness.attendance,
      start: start,
      allowedOffsets: [
        0,
        for (var second = 30; second <= 60; second += 5) second,
      ],
    );
    expect(harness.attendance.last['to'], start + 60);
    final row = await harness.container
        .read(attendanceOutboxRepositoryProvider)
        .getSection(harness.attendance.first['id'] as String);
    expect(row?.status, 'synced');
    expect(row?.syncedTo, row?.lastTo);
    expect(harness.metadata, hasLength(2));
  });

  testWidgets('pending attendance does not delay start, capture, or pause', (
    tester,
  ) async {
    final harness = _Harness(tester)
      ..blockAttendance = Completer<http.Response>();
    await harness.start(tester);
    await harness.controller.captureTestScreenshot();
    await harness.flush(tester);
    expect(harness.metadata, isEmpty);
    await harness.controller.pause();
    expect(harness.engine.status, TrackingStatus.paused);
    harness.blockAttendance!.complete(http.Response('{}', 200));
    harness.blockAttendance = null;
    await harness.flush(tester);
    expect(harness.metadata, hasLength(2));
  });

  testWidgets('auto-pause after idle does not close section a second time', (
    tester,
  ) async {
    final harness = _Harness(tester, autoPause: true);
    await harness.start(tester);
    await harness.advance(tester, const Duration(seconds: 40));
    harness.engine.emit(TrackingStatus.idle, idleAge: 20);
    await harness.flush(tester);
    expect(harness.engine.status, TrackingStatus.paused);
    final first = harness.attendance.first;
    final start = DateTime.utc(2026, 12, 3, 10).millisecondsSinceEpoch ~/ 1000;
    expect(first['from'], start);
    expect(first['to'], start);
    _expectAttendanceSequence(
      harness.attendance,
      start: start,
      allowedOffsets: [
        for (var second = 0; second <= 40; second += 5) second,
        20,
      ],
    );
    expect(
      harness.attendance.last['to'],
      (harness.attendance.first['from'] as int) + 20,
    );
  });

  group('idle / paused gap belongs to the section it follows', () {
    int epoch(int minute) =>
        DateTime.utc(2026, 12, 3, 10, minute).millisecondsSinceEpoch ~/ 1000;

    Future<AttendanceOutboxData> row(_Harness harness, String id) async {
      final found = await harness.container
          .read(attendanceOutboxRepositoryProvider)
          .getSection(id);
      if (found == null) fail('Expected outbox row $id.');
      return found;
    }

    testWidgets('idle 10:30 detected 10:35 return 10:40 extends section one', (
      tester,
    ) async {
      final lines = <String>[];
      await runZoned(
        () async {
          final harness = _Harness(tester, intervalMinutes: 10);
          await harness.start(tester);
          final id = harness.attendance.first['id'] as String;
          await harness.advance(tester, const Duration(minutes: 35));
          harness.engine.emit(TrackingStatus.idle, idleAge: 300);
          await harness.flush(tester);
          expect(harness.finalBody(id), containsPair('to', epoch(30)));
          await harness.advance(tester, const Duration(minutes: 5));
          harness.engine.emit(TrackingStatus.tracking);
          await harness.advance(tester, const Duration(minutes: 11));
          await harness.controller.stop();
          await harness.flush(tester);

          expect(harness.finalBody(id), {
            'id': id,
            'employmentId': 'user',
            'from': epoch(0),
            'to': epoch(40),
            'idleMs': 600000,
            'pausedMs': 0,
            'note': '',
            'projectId': null,
            'activity': _unknownActivity(1800),
          });
          final next = harness.attendance.firstWhere(
            (body) => body['id'] != id,
          );
          expect(next['from'], epoch(40));
          expect(harness.finalBody(next['id'] as String), {
            'id': next['id'],
            'employmentId': 'user',
            'from': epoch(40),
            'to': epoch(51),
            'idleMs': 0,
            'pausedMs': 0,
            'note': '',
            'projectId': null,
            'activity': _unknownActivity(660),
          });
          expect((await row(harness, id)).status, 'synced');

          // Screenshots exist only for the active parts of each section.
          final shots = await harness.db.select(harness.db.screenshots).get();
          for (final shot in shots) {
            final at = shot.takenAt.toUtc();
            if (shot.sectionId == id) {
              expect(at.isAfter(DateTime.utc(2026, 12, 3, 10, 30)), isFalse);
            } else {
              expect(at.isBefore(DateTime.utc(2026, 12, 3, 10, 40)), isFalse);
            }
          }
          expect(shots.where((shot) => shot.sectionId == id), isNotEmpty);
          expect(shots.where((shot) => shot.sectionId != id), isNotEmpty);

          // Local numbers keep their own idle accounting (5 min, not 10) and
          // the Today total is the whole tracked span.
          final sessions = await harness.db
              .select(harness.db.trackingSessions)
              .get();
          expect(
            sessions.fold<int>(0, (sum, row) => sum + row.idleMs),
            const Duration(minutes: 5).inMilliseconds,
          );
          final today = await harness.container
              .read(sessionRepositoryProvider)
              .trackedToday('user', now: harness.now.toLocal());
          expect(today, const Duration(minutes: 51));
        },
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => lines.add(line),
        ),
      );
      expect(
        lines.any(
          (line) =>
              line.startsWith('[witrack.sections] gap started type=idle') &&
              line.contains('start=2026-12-03T10:30:00.000Z'),
        ),
        isTrue,
      );
      expect(
        lines.any(
          (line) =>
              line.startsWith('[witrack.sections] gap ended type=idle') &&
              line.contains('end=2026-12-03T10:40:00.000Z') &&
              line.contains('idleMs=600000 pausedMs=0'),
        ),
        isTrue,
      );
      expect(
        lines.where(
          (line) =>
              line.startsWith('[witrack.sections] final payload') &&
              line.contains('to=2026-12-03T10:40:00.000Z idleMs=600000'),
        ),
        hasLength(1),
      );
    });

    testWidgets('manual pause 10:30 resume 10:40 extends section one', (
      tester,
    ) async {
      final harness = _Harness(tester, intervalMinutes: 10);
      await harness.start(tester);
      final id = harness.attendance.first['id'] as String;
      await harness.advance(tester, const Duration(minutes: 30));
      await harness.controller.pause();
      await harness.advance(tester, const Duration(minutes: 10));
      await harness.controller.resume();
      await harness.advance(tester, const Duration(minutes: 1));
      expect(harness.finalBody(id), containsPair('from', epoch(0)));
      expect(harness.finalBody(id), containsPair('to', epoch(40)));
      expect(harness.finalBody(id), containsPair('pausedMs', 600000));
      expect(harness.finalBody(id), containsPair('idleMs', 0));
      final next = harness.attendance.firstWhere((body) => body['id'] != id);
      expect(next['from'], epoch(40));
      expect(harness.engine.captures, greaterThan(0));
    });

    testWidgets('idle then auto-pause then resume splits the gap by type', (
      tester,
    ) async {
      final harness = _Harness(tester, autoPause: true, intervalMinutes: 10);
      await harness.start(tester);
      final id = harness.attendance.first['id'] as String;
      await harness.advance(tester, const Duration(minutes: 35));
      harness.engine.emit(TrackingStatus.idle, idleAge: 300);
      await harness.flush(tester);
      expect(harness.engine.status, TrackingStatus.paused);
      await harness.advance(tester, const Duration(minutes: 5));
      await harness.controller.resume();
      await harness.flush(tester);
      final body = harness.finalBody(id);
      expect(body['from'], epoch(0));
      expect(body['to'], epoch(40));
      expect(body['idleMs'], 300000);
      expect(body['pausedMs'], 300000);
      expect(
        (body['idleMs'] as int) + (body['pausedMs'] as int),
        ((body['to'] as int) - epoch(30)) * 1000,
      );
      final next = harness.attendance.firstWhere((item) => item['id'] != id);
      expect(next['from'], epoch(40));
    });

    for (final paused in [true, false]) {
      testWidgets(
        'stop while ${paused ? 'paused' : 'idle'} closes at stop time with the gap',
        (tester) async {
          final harness = _Harness(tester, intervalMinutes: 10);
          await harness.start(tester);
          final id = harness.attendance.first['id'] as String;
          await harness.advance(tester, const Duration(minutes: 30));
          if (paused) {
            await harness.controller.pause();
          } else {
            await harness.advance(tester, const Duration(minutes: 5));
            harness.engine.emit(TrackingStatus.idle, idleAge: 300);
          }
          await harness.advance(tester, Duration(minutes: paused ? 4 : 3));
          await harness.controller.stop();
          await harness.flush(tester);
          final end = paused ? 34 : 38;
          expect(harness.finalBody(id), {
            'id': id,
            'employmentId': 'user',
            'from': epoch(0),
            'to': epoch(end),
            'idleMs': paused ? 0 : 480000,
            'pausedMs': paused ? 240000 : 0,
            'note': '',
            'projectId': null,
            'activity': _unknownActivity(1800),
          });
          expect(harness.attendance.map((body) => body['id']).toSet(), {id});
          final saved = await row(harness, id);
          expect(saved.closed, isTrue);
          expect(saved.status, 'synced');
          expect(saved.lastTo.toUtc(), DateTime.utc(2026, 12, 3, 10, end));
        },
      );
    }

    testWidgets('gap heartbeats about once a minute while ongoing', (
      tester,
    ) async {
      final harness = _Harness(tester, intervalMinutes: 10);
      await harness.start(tester);
      final id = harness.attendance.first['id'] as String;
      await harness.advance(tester, const Duration(minutes: 30));
      await harness.controller.pause();
      await harness.flush(tester);
      final before = harness.attendance.length;
      await harness.advance(tester, const Duration(seconds: 59));
      expect(harness.attendance.length, before);
      await harness.advance(tester, const Duration(seconds: 1));
      expect(harness.attendance.length, before + 1);
      expect(harness.finalBody(id), containsPair('to', epoch(31)));
      expect(harness.finalBody(id), containsPair('pausedMs', 60000));
      await harness.advance(tester, const Duration(minutes: 2));
      expect(harness.attendance.length, before + 3);
      expect(harness.finalBody(id), containsPair('pausedMs', 180000));
      await harness.controller.stop();
    });

    testWidgets('crash during the gap recovers at the last heartbeat', (
      tester,
    ) async {
      final harness = _Harness(tester, intervalMinutes: 10);
      await harness.start(tester);
      final id = harness.attendance.first['id'] as String;
      await harness.advance(tester, const Duration(minutes: 30));
      await harness.controller.pause();
      await harness.advance(tester, const Duration(minutes: 3, seconds: 30));
      final recovered = await harness.container
          .read(attendanceOutboxWorkerProvider)
          .recoverInterruptedSections();
      expect(recovered, 0);
      final saved = await row(harness, id);
      expect(saved.closed, isTrue);
      expect(saved.lastTo.toUtc(), DateTime.utc(2026, 12, 3, 10, 33));
      expect(saved.pausedMs, 180000);
      expect(saved.idleMs, 0);
      expect(saved.status, 'synced');
      await harness.controller.stop();
    });

    testWidgets('offline for the whole gap sends the extended section first', (
      tester,
    ) async {
      final harness = _Harness(tester, intervalMinutes: 10);
      await harness.start(tester);
      final id = harness.attendance.first['id'] as String;
      await harness.advance(tester, const Duration(minutes: 30));
      harness.failAttendance = true;
      await harness.controller.pause();
      await harness.advance(tester, const Duration(minutes: 10));
      await harness.controller.resume();
      await harness.advance(tester, const Duration(minutes: 1));
      final stale = await row(harness, id);
      expect(stale.lastTo.toUtc(), DateTime.utc(2026, 12, 3, 10, 40));
      expect(stale.status, 'pending');
      expect(stale.syncedTo?.isBefore(stale.lastTo), isTrue);

      final marker = harness.attendance.length;
      harness.failAttendance = false;
      await harness.advance(tester, const Duration(minutes: 6));
      final sent = harness.attendance.sublist(marker);
      expect(sent.first['id'], id);
      expect(sent.first['to'], epoch(40));
      expect(sent.first['pausedMs'], 600000);
      final nextIndex = sent.indexWhere((body) => body['id'] != id);
      expect(nextIndex, isPositive);
      expect(sent.sublist(nextIndex).every((body) => body['id'] != id), isTrue);
      expect(sent[nextIndex]['from'], epoch(40));
      final healed = await row(harness, id);
      expect(healed.status, 'synced');
      expect(healed.syncedTo, healed.lastTo);
    });

    testWidgets('sum(to - from) - (idle + paused) equals the active time', (
      tester,
    ) async {
      final harness = _Harness(tester, intervalMinutes: 10);
      await harness.start(tester);
      await harness.advance(tester, const Duration(minutes: 10));
      await harness.controller.pause();
      await harness.advance(tester, const Duration(minutes: 5));
      await harness.controller.resume();
      await harness.advance(tester, const Duration(minutes: 13));
      harness.engine.emit(TrackingStatus.idle, idleAge: 180);
      await harness.advance(tester, const Duration(minutes: 5));
      harness.engine.emit(TrackingStatus.tracking);
      await harness.advance(tester, const Duration(minutes: 7));
      await harness.controller.stop();
      await harness.flush(tester);

      final ids = harness.attendance.map((body) => body['id']).toSet();
      final sections = [for (final id in ids) harness.finalBody(id as String)]
        ..sort((a, b) => (a['from'] as int).compareTo(b['from'] as int));
      expect(sections, hasLength(3));
      for (var index = 1; index < sections.length; index++) {
        expect(sections[index]['from'], sections[index - 1]['to']);
      }
      var backendTotal = 0;
      for (final body in sections) {
        backendTotal +=
            ((body['to'] as int) - (body['from'] as int)) * 1000 -
            (body['idleMs'] as int) -
            (body['pausedMs'] as int);
      }
      // 10 + 10 (15..25) + 7 active minutes; 5 paused and 8 idle excluded.
      expect(backendTotal, const Duration(minutes: 27).inMilliseconds);
      expect(sections.map((body) => body['pausedMs']), [300000, 0, 0]);
      expect(sections.map((body) => body['idleMs']), [0, 480000, 0]);
    });
  });
}
