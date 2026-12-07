import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/providers.dart';
import 'package:witrack/data/settings/settings_repository.dart';
import 'package:witrack/data/tracking/session_repository.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';
import 'package:witrack/domain/tracking/session_clock.dart';
import 'package:witrack/domain/tracking/tracking_state.dart';
import 'package:witrack/features/auth/auth_controller.dart';
import 'package:witrack/features/tracking/tracking_controller.dart';
import 'package:witrack/platform/tracking_engine.dart';

const _user = AuthUser(
  id: 'policy-user',
  email: 'user@example.test',
  displayName: 'User',
  token: 'private-test-token',
);

Map<String, dynamic> _policy({Object enabled = 1, Object interval = 1}) => {
  'data': {
    'id': 1,
    'organization_id': 38,
    'screenshot_enabled': enabled,
    'screenshot_interval_minutes': interval,
    'idle_threshold_minutes': 5,
    'auto_pause_on_idle': 0,
    'exclude_idle_from_active': 1,
    'collect_window_titles': 0,
    'notify_on_screenshot': 1,
    'created_at': null,
    'updated_at': '2026-12-02 11:55:01',
  },
};

class _Auth extends AuthController {
  _Auth({this.restored = false});
  final bool restored;
  @override
  AuthState build() =>
      AuthState(user: restored ? _user : null, isLoading: false);
  void login() => state = const AuthState(user: _user, isLoading: false);
}

class _Engine implements TrackingEngine {
  int? idleThreshold;
  bool? autoPause;
  bool? titles;
  int captures = 0;
  @override
  Stream<TrackingStatusEvent> get statusEvents => const Stream.empty();
  @override
  Stream<ActivitySampleEvent> get activitySamples => const Stream.empty();
  @override
  Stream<ForegroundAppEvent> get foregroundApps => const Stream.empty();
  @override
  Future<void> updatePolicies({
    required int idleThresholdSeconds,
    required bool autoPauseOnIdle,
    bool collectWindowTitles = false,
  }) async {
    idleThreshold = idleThresholdSeconds;
    autoPause = autoPauseOnIdle;
    titles = collectWindowTitles;
  }

  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<List<CapturedDisplayImage>> captureDisplays() async {
    captures++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _flush(WidgetTester tester) async {
  for (var attempt = 0; attempt < 8; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
}

Future<void> _act(WidgetTester tester, Future<void> Function() action) async {
  final pending = action();
  await _flush(tester);
  await pending;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    await AppEnv.initialize(
      overrides: {
        'API_BASE_URL': 'https://php.example.test/api/',
        'S3_SIGNING_API_BASE_URL': 'https://uploader.example.test/api/',
        'ENABLE_REMOTE_POLICY_SYNC': 'false',
      },
      loadFiles: false,
    );
  });

  for (final truth in [1, '1', true]) {
    test(
      'GET ignores write flag and accepts ${truth.runtimeType} $truth',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final client = MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url, AppEnv.apiUri('tracker/settings'));
          expect(request.headers['Authorization'], 'Bearer private-test-token');
          final payload = _policy(enabled: truth, interval: '1');
          final data = payload['data'] as Map<String, dynamic>;
          final falsity = truth is String
              ? '0'
              : truth is bool
              ? false
              : 0;
          for (final key in [
            'exclude_idle_from_active',
            'notify_on_screenshot',
          ]) {
            data[key] = truth;
          }
          for (final key in ['auto_pause_on_idle', 'collect_window_titles']) {
            data[key] = falsity;
          }
          return http.Response(jsonEncode(payload), 200);
        });
        addTearDown(client.close);
        final settings = await SettingsRepository(
          db,
          client: client,
        ).loadRemote(token: _user.token!);
        expect(settings!.screenshotEnabled, isTrue);
        expect(settings.screenshotIntervalMinutes, 1);
        expect(settings.idleThresholdMinutes, 5);
        expect(settings.autoPauseOnIdle, isFalse);
        expect(settings.excludeIdleFromActive, isTrue);
        expect(settings.collectWindowTitles, isFalse);
        expect(settings.notifyOnScreenshot, isTrue);
      },
    );
  }

  test(
    'merge preserves local-only fields and all remote rules are cached',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = SettingsRepository(db);
      await repository.save(
        const TrackingSettings(
          onboardingCompleted: true,
          minimizeToTray: false,
        ),
      );
      await repository.cacheRemote(
        const TrackingSettings(
          screenshotEnabled: false,
          screenshotIntervalMinutes: 45,
          idleThresholdMinutes: 8,
          autoPauseOnIdle: true,
          excludeIdleFromActive: false,
          collectWindowTitles: true,
          notifyOnScreenshot: false,
        ),
      );
      final cached = await repository.load();
      expect(cached.onboardingCompleted, isTrue);
      expect(cached.minimizeToTray, isFalse);
      expect(cached.screenshotEnabled, isFalse);
      expect(cached.screenshotIntervalMinutes, 45);
      expect(cached.idleThresholdMinutes, 8);
      expect(cached.autoPauseOnIdle, isTrue);
      expect(cached.excludeIdleFromActive, isFalse);
      expect(cached.collectWindowTitles, isTrue);
      expect(cached.notifyOnScreenshot, isFalse);
    },
  );

  test(
    'reopening the database retains the merged organization cache',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'witrack-policy-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/settings.sqlite');
      final first = AppDatabase(NativeDatabase(file));
      final repository = SettingsRepository(first);
      await repository.save(
        const TrackingSettings(
          onboardingCompleted: true,
          minimizeToTray: false,
        ),
      );
      await repository.cacheRemote(
        const TrackingSettings(
          screenshotIntervalMinutes: 1,
          screenshotEnabled: false,
          notifyOnScreenshot: false,
        ),
      );
      await first.close();
      final reopened = AppDatabase(NativeDatabase(file));
      addTearDown(reopened.close);
      final cached = await SettingsRepository(reopened).load();
      expect(cached.screenshotIntervalMinutes, 1);
      expect(cached.screenshotEnabled, isFalse);
      expect(cached.notifyOnScreenshot, isFalse);
      expect(cached.onboardingCompleted, isTrue);
      expect(cached.minimizeToTray, isFalse);
    },
  );

  test('interval accepts over 15 and guards invalid bounds', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    for (final entry in {45: 45, 0: 1, -8: 1, 999: 240}.entries) {
      final client = MockClient(
        (_) async =>
            http.Response(jsonEncode(_policy(interval: entry.key)), 200),
      );
      final next = await SettingsRepository(
        db,
        client: client,
      ).loadRemote(token: _user.token!);
      expect(next!.screenshotIntervalMinutes, entry.value);
      client.close();
    }
  });

  for (final restored in [false, true]) {
    testWidgets(
      'auth ${restored ? 'restore' : 'login'} refreshes while stopped and while tracking',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        var enabled = true;
        var interval = 1;
        var requests = 0;
        final client = MockClient((_) async {
          requests++;
          return http.Response(
            jsonEncode(_policy(enabled: enabled, interval: interval)),
            200,
          );
        });
        final repository = SettingsRepository(db, client: client);
        final engine = _Engine();
        final api = TrackerApiController(
          client: MockClient((_) async => http.Response('{}', 200)),
        );
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            authControllerProvider.overrideWith(
              () => _Auth(restored: restored),
            ),
            settingsRepositoryProvider.overrideWithValue(repository),
            trackingEngineProvider.overrideWithValue(engine),
            trackerApiControllerProvider.overrideWithValue(api),
          ],
        );
        addTearDown(() async {
          container.dispose();
          client.close();
          api.close();
          await db.close();
        });
        container.read(trackingControllerProvider);
        await _flush(tester);
        expect(requests, restored ? 1 : 0);
        if (!restored) {
          (container.read(authControllerProvider.notifier) as _Auth).login();
          await _flush(tester);
        }
        expect(requests, 1);
        expect(
          await tester
              .runAsync(repository.load)
              .then((value) => value!.screenshotIntervalMinutes),
          1,
        );
        expect(engine.idleThreshold, 300);
        expect(engine.autoPause, isFalse);
        expect(engine.titles, isFalse);
        enabled = false;
        await tester.pump(const Duration(minutes: 1));
        await _flush(tester);
        expect(requests, 2);
        expect(
          (await tester.runAsync(repository.load))!.screenshotEnabled,
          isFalse,
        );
        enabled = true;
        final controller = container.read(trackingControllerProvider.notifier);
        final beforeStart = DateTime.now();
        await _act(tester, controller.start);
        final afterStart = DateTime.now();
        expect(requests, 3);
        expect(
          container.read(trackingControllerProvider).status,
          TrackingStatus.tracking,
        );
        final scheduled = container
            .read(trackingControllerProvider)
            .nextScreenshotAt!;
        expect(
          scheduled.isBefore(beforeStart.add(const Duration(seconds: 30))),
          isFalse,
        );
        expect(
          scheduled.isAfter(afterStart.add(const Duration(seconds: 60))),
          isFalse,
        );
        await tester.pump(const Duration(minutes: 1));
        await _flush(tester);
        expect(engine.captures, 1);
        interval = 45;
        final beforeReload = DateTime.now();
        await _act(tester, controller.reloadSettings);
        final afterReload = DateTime.now();
        final next = container
            .read(trackingControllerProvider)
            .nextScreenshotAt!;
        expect(
          next.isBefore(beforeReload.add(const Duration(seconds: 1350))),
          isFalse,
        );
        expect(
          next.isAfter(afterReload.add(const Duration(seconds: 2700))),
          isFalse,
        );
        enabled = false;
        await _act(tester, controller.reloadSettings);
        expect(
          container.read(trackingControllerProvider).nextScreenshotAt,
          isNull,
        );
        final previousCaptures = engine.captures;
        await tester.pump(const Duration(minutes: 1));
        await _flush(tester);
        expect(engine.captures, previousCaptures);
        await _act(tester, () => controller.stop(force: true));
        final before = requests;
        await tester.pump(const Duration(minutes: 1));
        await _flush(tester);
        expect(requests, before + 1);
      },
    );
  }

  for (final failure in ['500', '401', '404', 'invalid', 'network']) {
    testWidgets('$failure retains cache without crash or request storm', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        if (failure == 'network') throw http.ClientException('offline');
        return http.Response(
          failure == 'invalid' ? 'not-json' : '{}',
          int.tryParse(failure) ?? 200,
        );
      });
      final repository = SettingsRepository(db, client: client);
      await tester.runAsync(
        () => repository.save(
          const TrackingSettings(
            screenshotIntervalMinutes: 37,
            onboardingCompleted: true,
          ),
        ),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          authControllerProvider.overrideWith(() => _Auth(restored: true)),
          settingsRepositoryProvider.overrideWithValue(repository),
          trackingEngineProvider.overrideWithValue(_Engine()),
        ],
      );
      addTearDown(() async {
        container.dispose();
        client.close();
        await db.close();
      });
      container.read(trackingControllerProvider);
      await _flush(tester);
      expect(requests, 1);
      final cached = (await tester.runAsync(repository.load))!;
      expect(cached.screenshotIntervalMinutes, 37);
      expect(cached.onboardingCompleted, isTrue);
      await tester.pump(const Duration(minutes: 1));
      await _flush(tester);
      expect(requests, failure == '401' ? 1 : 2);
      await tester.pump(const Duration(minutes: 1));
      await _flush(tester);
      expect(requests, failure == '401' ? 1 : 2);
    });
  }

  testWidgets('concurrent bootstrap and reload share one request', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final response = Completer<http.Response>();
    var requests = 0;
    final client = MockClient((_) {
      requests++;
      return response.future;
    });
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        authControllerProvider.overrideWith(() => _Auth(restored: true)),
        settingsRepositoryProvider.overrideWithValue(
          SettingsRepository(db, client: client),
        ),
        trackingEngineProvider.overrideWithValue(_Engine()),
      ],
    );
    addTearDown(() async {
      container.dispose();
      client.close();
      await db.close();
    });
    container.read(trackingControllerProvider);
    await _flush(tester);
    final controller = container.read(trackingControllerProvider.notifier);
    final first = controller.reloadSettings();
    final second = controller.reloadSettings();
    await _flush(tester);
    expect(requests, 1);
    response.complete(http.Response(jsonEncode(_policy()), 200));
    await _flush(tester);
    await Future.wait([first, second]);
    expect(requests, 1);
  });

  test(
    'productivity includes idle only when permitted, preserving input pulses',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = SessionRepository(db);
      final start = DateTime.utc(2026, 12, 2);
      await repository.addActivitySample(
        sessionId: 'session',
        sampledAt: start,
        secondsSinceLastInput: 0,
        isActiveSignal: true,
      );
      await repository.addActivitySample(
        sessionId: 'session',
        sampledAt: start.add(const Duration(seconds: 10)),
        secondsSinceLastInput: 600,
        isActiveSignal: false,
      );
      for (final exclude in [true, false]) {
        final result = await repository.productivityForWindow(
          sessionId: 'session',
          windowStart: start,
          windowEnd: start.add(const Duration(minutes: 1)),
          excludeIdleFromActive: exclude,
        );
        expect(result.percent, exclude ? 50 : 100);
        expect(result.inputPulses, 1);
      }
    },
  );

  test('idle inclusion accrues active instead of double-counting', () {
    final clock = SessionClock();
    final start = DateTime.utc(2026, 12, 2);
    clock.start(start);
    clock.transition(
      TrackingStatus.idle,
      start.add(const Duration(minutes: 1)),
    );
    clock.tick(start.add(const Duration(minutes: 2)));
    clock.excludeIdleFromActive = false;
    clock.tick(start.add(const Duration(minutes: 3)));
    expect(clock.active, const Duration(minutes: 2));
    expect(clock.idle, const Duration(minutes: 1));
    expect(clock.elapsed, const Duration(minutes: 3));
  });
}
