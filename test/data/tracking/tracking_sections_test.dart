import 'dart:async';
import 'dart:convert';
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
  _Settings(super.db, {this.autoPause = false});
  final bool autoPause;
  TrackingSettings get settings => TrackingSettings(
    screenshotIntervalMinutes: 1,
    autoPauseOnIdle: autoPause,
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

  @override
  Stream<TrackingStatusEvent> get statusEvents => statuses.stream;
  @override
  Stream<ActivitySampleEvent> get activitySamples => const Stream.empty();
  @override
  Stream<ForegroundAppEvent> get foregroundApps => const Stream.empty();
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
  Future<void> dispose() => statuses.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Harness {
  _Harness(WidgetTester tester, {bool autoPause = false}) {
    engine = _Engine(() => now);
    api = TrackerApiController(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/tracker/attendance')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          attendance.add(body);
          if (blockAttendance != null) return blockAttendance!.future;
          return http.Response('{}', failAttendance ? 503 : 200);
        }
        if (request.url.path.endsWith('/v1/screenshots/meta')) {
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
          _Settings(db, autoPause: autoPause),
        ),
        screenshotStoreProvider.overrideWithValue(_Store(db)),
        trackerApiControllerProvider.overrideWithValue(api),
        trackingControllerProvider.overrideWith(
          () => TrackingController(now: () => now),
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
  late final TrackerApiController api;
  late final ProviderContainer container;
  late final TrackingController controller;
  bool failAttendance = false;
  Completer<http.Response>? blockAttendance;
  Future<void> advance(WidgetTester tester, Duration by) async {
    now = now.add(by);
    await tester.pump(by);
    await flush(tester);
  }

  Future<void> flush(WidgetTester tester) async {
    for (var turn = 0; turn < 30; turn++) {
      await tester.pump();
    }
  }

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
      expect(harness.attendance, hasLength(6));
      expect(harness.attendance.map((body) => body['id']).toSet(), {id});
      expect(harness.attendance.last, containsPair('to', start + 300));
      for (final body in harness.attendance) {
        expect(body['from'], start);
        expect(body['to'] as int, greaterThanOrEqualTo(start));
        expect(body['idleMs'], 0);
        expect(body['pausedMs'], 0);
      }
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
      final count = harness.attendance.length;
      await harness.advance(tester, const Duration(minutes: 2));
      await harness.controller.captureTestScreenshot();
      expect(harness.engine.captures, 0);
      expect(harness.attendance.length, count);
      expect(
        harness.container.read(trackingControllerProvider).nextScreenshotAt,
        isNull,
      );
      await harness.controller.resume();
      await harness.advance(tester, const Duration(minutes: 1));
      final next = harness.attendance.last;
      expect(next['id'], isNot(first['id']));
      expect(next['from'] as int, greaterThanOrEqualTo(first['to'] as int));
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
      expect(harness.attendance, hasLength(2));
      expect(harness.attendance.last['id'], harness.attendance.first['id']);
      expect(
        harness.attendance.last['to'],
        (harness.attendance.first['from'] as int) + 5,
      );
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
      expect(harness.attendance, hasLength(2));
    },
  );

  testWidgets(
    'failed final close attempts three times without blocking pause',
    (tester) async {
      final harness = _Harness(tester);
      await harness.start(tester);
      harness.failAttendance = true;
      await harness.controller.pause();
      await harness.flush(tester);
      expect(harness.engine.status, TrackingStatus.paused);
      await harness.advance(tester, const Duration(milliseconds: 250));
      await harness.advance(tester, const Duration(milliseconds: 500));
      expect(harness.attendance, hasLength(4));
      expect(harness.attendance.skip(1).map((body) => body['id']).toSet(), {
        harness.attendance.first['id'],
      });
      expect(
        harness.container.read(trackingControllerProvider).errorMessage,
        contains('3 attempts'),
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
    expect(harness.attendance, hasLength(2));
    expect(harness.attendance.last['id'], harness.attendance.first['id']);
    expect(harness.metadata, hasLength(2));
  });

  testWidgets('pending attendance does not delay start, capture, or pause', (
    tester,
  ) async {
    final harness = _Harness(tester)
      ..blockAttendance = Completer<http.Response>();
    await harness.start(tester);
    await harness.advance(tester, const Duration(minutes: 1));
    expect(harness.metadata, hasLength(2));
    await harness.controller.pause();
    expect(harness.engine.status, TrackingStatus.paused);
    harness.blockAttendance!.complete(http.Response('{}', 200));
    harness.blockAttendance = null;
    await harness.flush(tester);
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
    expect(harness.attendance, hasLength(2));
    expect(
      harness.attendance.last['to'],
      (harness.attendance.first['from'] as int) + 20,
    );
  });
}
