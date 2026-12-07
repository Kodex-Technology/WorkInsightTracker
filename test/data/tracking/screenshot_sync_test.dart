import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/providers.dart';
import 'package:witrack/data/screenshots/screenshot_store.dart';
import 'package:witrack/data/settings/settings_repository.dart';
import 'package:witrack/data/tracking/attendance_outbox_repository.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';
import 'package:witrack/features/auth/auth_controller.dart';
import 'package:witrack/features/screenshots/screenshots_screen.dart';
import 'package:witrack/features/tracking/tracking_controller.dart';
import 'package:witrack/platform/tracking_engine.dart';

const _user = AuthUser(
  id: 'user',
  email: 'user@example.test',
  displayName: 'User',
  token: 'test-token',
);
const _id = 'c29cd4ee-0387-4e51-9223-1625d812e7e6';
const _key = 'users/uuser/2026-12-02/$_id.png';
const _freshUrl = 'https://storage.example.test/image?signature=fresh';

class _Auth extends AuthController {
  @override
  AuthState build() => const AuthState(isLoading: false);

  void setUser(AuthUser? user) =>
      state = AuthState(user: user, isLoading: false);
}

class _Engine implements TrackingEngine {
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
  }) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends SettingsRepository {
  _Settings(super.db);
  @override
  Future<TrackingSettings> load() async => const TrackingSettings();
}

class _Store extends ScreenshotStore {
  _Store(super.db, this.row);
  Screenshot row;

  @override
  Future<List<Screenshot>> getPendingUploads() async =>
      row.uploadStatus == 'uploaded' ? [] : [row];

  @override
  Stream<List<Screenshot>> watchFiltered(
    ScreenshotFilter filter, {
    int limit = 200,
  }) => Stream.value([row]);

  @override
  Future<void> upsertRemoteScreenshot({
    required String id,
    required String sessionId,
    required String userId,
    required String objectKey,
    required String s3Url,
    required DateTime takenAt,
    String? takenDay,
    int displayIndex = 0,
    int byteSize = 0,
  }) async {
    row = row.copyWith(
      takenAt: takenAt,
      takenDay: Value(takenDay),
      s3ObjectKey: Value(objectKey),
      uploadStatus: const Value('uploaded'),
      metadataJson: Value(jsonEncode({'userId': userId, 's3Url': s3Url})),
    );
  }

  @override
  Future<void> updateUploadStatus({
    required String id,
    required String status,
    String? s3ObjectKey,
    String? s3Url,
    DateTime? uploadedAt,
  }) async {
    final metadata =
        jsonDecode(row.metadataJson ?? '{}') as Map<String, dynamic>;
    if (s3Url != null) metadata['s3Url'] = s3Url;
    row = row.copyWith(
      uploadStatus: Value(status),
      s3ObjectKey: Value(s3ObjectKey ?? row.s3ObjectKey),
      uploadedAt: Value(uploadedAt ?? row.uploadedAt),
      metadataJson: Value(jsonEncode(metadata)),
    );
  }
}

Screenshot _row({String status = 'failed', String? url}) => Screenshot(
  id: _id,
  sessionId: 'session',
  displayIndex: 1,
  takenAt: DateTime.utc(2026, 12, 1, 23),
  takenDay: '2026-12-01',
  filePath: '/encrypted-local-file',
  width: 1,
  height: 1,
  byteSize: 4,
  isTestCapture: false,
  uploadStatus: status,
  s3ObjectKey: _key,
  uploadedAt: status == 'uploaded' ? DateTime.now().toUtc() : null,
  metadataJson: jsonEncode({'userId': _user.id, 's3Url': ?url}),
);

Future<void> _markAttendanceSynced(AppDatabase db, String sectionId) async {
  final repository = AttendanceOutboxRepository(db);
  final startedAt = DateTime.utc(2026, 12, 1, 23);
  await repository.saveSection(
    sectionId: sectionId,
    userId: _user.id,
    startedAt: startedAt,
    lastTo: startedAt,
    idleMs: 0,
    pausedMs: 0,
    projectId: null,
    note: null,
    closed: true,
  );
  await repository.markSynced(sectionId, startedAt);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppEnv.initialize(
      overrides: {
        'APP_ENV': 'development',
        'API_BASE_URL': 'https://php.example.test/api/',
        'S3_SIGNING_API_BASE_URL': 'https://uploader.example.test/api/',
      },
      loadFiles: false,
    );
  });

  for (final scenario in ['legacy', 'rejected', 'disabled', 'offline']) {
    testWidgets('attendance gate permits screenshot for $scenario', (
      tester,
    ) async {
      await AppEnv.initialize(
        overrides: {
          'APP_ENV': 'development',
          'API_BASE_URL': 'https://php.example.test/api/',
          'S3_SIGNING_API_BASE_URL': 'https://uploader.example.test/api/',
          'ENABLE_ATTENDANCE_INTEGRATION': scenario == 'disabled'
              ? 'false'
              : 'true',
        },
        loadFiles: false,
      );
      final db = AppDatabase(NativeDatabase.memory());
      final repository = AttendanceOutboxRepository(db);
      final capturedAt = DateTime.now().toUtc();
      if (scenario != 'legacy') {
        await repository.saveSection(
          sectionId: 'session',
          userId: _user.id,
          startedAt: capturedAt,
          lastTo: capturedAt,
          idleMs: 0,
          pausedMs: 0,
          projectId: null,
          note: null,
          closed: false,
        );
        if (scenario == 'rejected') {
          await repository.markRejected('session', 'http_422');
        }
      }
      final store = _Store(db, _row().copyWith(takenAt: capturedAt));
      var offline = scenario == 'offline';
      final requests = <http.Request>[];
      final api = TrackerApiController(
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.path.endsWith('/tracker/attendance')) {
            return http.Response('{}', offline ? 503 : 200);
          }
          if (request.url.path.endsWith('/v1/screenshots/url')) {
            return http.Response(jsonEncode({'url': _freshUrl}), 200);
          }
          return http.Response('{}', 200);
        }),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          authControllerProvider.overrideWith(_Auth.new),
          trackingEngineProvider.overrideWithValue(_Engine()),
          settingsRepositoryProvider.overrideWithValue(_Settings(db)),
          screenshotStoreProvider.overrideWithValue(store),
          trackerApiControllerProvider.overrideWithValue(api),
        ],
      );
      addTearDown(() async {
        container.dispose();
        api.close();
        await db.close();
      });
      container.read(trackingControllerProvider);
      (container.read(authControllerProvider.notifier) as _Auth).setUser(_user);
      for (var i = 0; i < 30; i++) {
        await tester.pump();
      }
      if (offline) {
        expect(
          requests.any(
            (r) => r.url.path.endsWith('/tracker/screenshots/metadata'),
          ),
          isFalse,
        );
        expect(store.row.uploadStatus, 'pending');
        offline = false;
        await container
            .read(attendanceOutboxWorkerProvider)
            .syncPending(force: true);
        await tester.pump(const Duration(seconds: 30));
        for (var i = 0; i < 30; i++) {
          await tester.pump();
        }
      }
      expect(
        requests.any(
          (r) => r.url.path.endsWith('/tracker/screenshots/metadata'),
        ),
        isTrue,
      );
      expect(store.row.uploadStatus, 'uploaded');
    });
  }

  for (final sectionId in <String?>[null, 'persisted-section']) {
    testWidgets(
      'retry refreshes link without reupload; 422 waits until login section=$sectionId',
      (tester) async {
        final lines = <String>[];
        await runZoned(
          () async {
            final db = AppDatabase(NativeDatabase.memory());
            await _markAttendanceSynced(db, sectionId ?? 'session');
            final store = _Store(
              db,
              _row().copyWith(sectionId: Value(sectionId)),
            );
            final requests = <http.Request>[];
            var fail = true;
            final api = TrackerApiController(
              client: MockClient((request) async {
                requests.add(request);
                if (request.url.path.endsWith('/v1/screenshots/url')) {
                  return http.Response(jsonEncode({'url': _freshUrl}), 200);
                }
                return fail
                    ? http.Response('{"errors":{"s3_url":["Bad URL"]}}', 422)
                    : http.Response('{"message":"saved"}', 201);
              }),
            );
            final container = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                authControllerProvider.overrideWith(_Auth.new),
                trackingEngineProvider.overrideWithValue(_Engine()),
                settingsRepositoryProvider.overrideWithValue(_Settings(db)),
                screenshotStoreProvider.overrideWithValue(store),
                trackerApiControllerProvider.overrideWithValue(api),
              ],
            );
            addTearDown(() async {
              container.dispose();
              api.close();
              await db.close();
            });
            container.read(trackingControllerProvider);
            await tester.pump();
            (container.read(authControllerProvider.notifier) as _Auth).setUser(
              _user,
            );
            for (var i = 0; i < 10; i++) {
              await tester.pump(const Duration(milliseconds: 1));
            }
            expect(store.row.uploadStatus, 'failed');
            expect(store.row.uploadedAt, isNull);
            expect(requests.map((r) => r.method), ['GET', 'POST']);
            expect(
              requests[1].url.path,
              endsWith('/tracker/screenshots/metadata'),
            );
            expect(
              jsonDecode(requests[1].body),
              containsPair('s3_url', _freshUrl),
            );
            expect(
              jsonDecode(requests[1].body),
              containsPair('session_id', sectionId ?? 'session'),
            );
            expect(
              jsonDecode(requests[1].body),
              containsPair('taken_day', '2026-12-02'),
            );
            expect(
              lines.any(
                (line) =>
                    line.contains('PHP-API-ISSUE:') &&
                    line.contains('"s3_url":["Bad URL"]'),
              ),
              isTrue,
              reason: lines.join('\n'),
            );
            await tester.pump(const Duration(seconds: 31));
            await tester.pump();
            expect(requests.length, 2);

            fail = false;
            final auth =
                container.read(authControllerProvider.notifier) as _Auth;
            auth.setUser(null);
            auth.setUser(_user);
            for (var i = 0; i < 10; i++) {
              await tester.pump();
            }
            expect(requests.map((r) => r.method), [
              'GET',
              'POST',
              'GET',
              'POST',
            ]);
            expect(
              jsonDecode(requests[3].body),
              containsPair('session_id', sectionId ?? 'session'),
            );
            expect(store.row.uploadStatus, 'uploaded');
          },
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) {
              lines.add(line);
            },
          ),
        );
      },
    );
  }

  testWidgets('invalid retry link leaves the row failed without PHP call', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    await _markAttendanceSynced(db, 'session');
    final store = _Store(db, _row());
    final requests = <http.Request>[];
    final api = TrackerApiController(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode({'url': 'http://invalid.test/image'}),
          200,
        );
      }),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        authControllerProvider.overrideWith(_Auth.new),
        trackingEngineProvider.overrideWithValue(_Engine()),
        settingsRepositoryProvider.overrideWithValue(_Settings(db)),
        screenshotStoreProvider.overrideWithValue(store),
        trackerApiControllerProvider.overrideWithValue(api),
      ],
    );
    addTearDown(() async {
      container.dispose();
      api.close();
      await db.close();
    });
    container.read(trackingControllerProvider);
    await tester.pump();
    (container.read(authControllerProvider.notifier) as _Auth).setUser(_user);
    for (var i = 0; i < 10; i++) {
      await tester.pump();
    }
    expect(store.row.uploadStatus, 'failed');
    expect(store.row.uploadedAt, isNull);
    expect(requests.map((r) => r.method), ['GET']);
    expect(requests.single.url.path, endsWith('/v1/screenshots/url'));
  });

  test('gallery refreshes rejected stored URL and saves it to PHP', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final store = _Store(
      db,
      _row(status: 'uploaded', url: 'https://storage.example.test/expired'),
    );
    final requests = <http.Request>[];
    final api = TrackerApiController(
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/v1/screenshots/url')) {
          return http.Response(jsonEncode({'url': _freshUrl}), 200);
        }
        if (request.method == 'PUT') {
          expect(jsonDecode(request.body), {'s3_url': _freshUrl});
          return http.Response('{}', 200);
        }
        if (request.url.query.isEmpty) return http.Response('', 403);
        return http.Response.bytes([1, 2, 3], 200);
      }),
    );
    final container = ProviderContainer(
      overrides: [
        authControllerProvider.overrideWith(_Auth.new),
        screenshotStoreProvider.overrideWithValue(store),
        trackerApiControllerProvider.overrideWithValue(api),
      ],
    );
    addTearDown(() async {
      container.dispose();
      api.close();
      await db.close();
    });
    (container.read(authControllerProvider.notifier) as _Auth).setUser(_user);
    final bytes = await container.read(
      remoteScreenshotBytesProvider(store.row).future,
    );
    expect(bytes, Uint8List.fromList([1, 2, 3]));
    expect(requests.map((r) => r.method), ['GET', 'GET', 'PUT', 'GET']);
    expect(requests[2].url.path, endsWith('/tracker/screenshots/$_id/url'));
  });

  testWidgets('gallery imports s3_url and refreshes an expired listed link', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final store = _Store(db, _row());
    final requests = <http.Request>[];
    final now = DateTime.now();
    final day = ScreenshotStore.dayKey(now);
    final api = TrackerApiController(
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/tracker/screenshots')) {
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'id': _id,
                  'session_id': 'session',
                  'object_key': _key,
                  's3_url': 'https://storage.example.test/image?X-Amz-Date=20200101T000000Z&X-Amz-Expires=600',
                  'taken_at': now.toUtc().toIso8601String(),
                  'taken_day': day,
                  'display_index': 1,
                  'byte_size': 4,
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/v1/screenshots/url')) {
          return http.Response(jsonEncode({'url': _freshUrl}), 200);
        }
        return http.Response('{}', 200);
      }),
    );
    final container = ProviderContainer(
      overrides: [
        authControllerProvider.overrideWith(_Auth.new),
        screenshotStoreProvider.overrideWithValue(store),
        trackerApiControllerProvider.overrideWithValue(api),
      ],
    );
    addTearDown(() async {
      container.dispose();
      api.close();
      await db.close();
    });
    (container.read(authControllerProvider.notifier) as _Auth).setUser(_user);
    final subscription = container.listen(screenshotsProvider, (_, _) {});
    addTearDown(subscription.close);
    final future = container.read(screenshotsProvider.future);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(requests.map((r) => r.method), ['GET', 'GET', 'PUT']);
    expect(container.read(screenshotsProvider).hasValue, isTrue);
    final rows = await future;
    expect(rows.single.id, _id);
    expect(rows.single.takenDay, day);
    expect(jsonDecode(rows.single.metadataJson!)['s3Url'], _freshUrl);
    expect(requests[2].url.path, endsWith('/tracker/screenshots/$_id/url'));
    expect(jsonDecode(requests[2].body), {'s3_url': _freshUrl});
  });
}
