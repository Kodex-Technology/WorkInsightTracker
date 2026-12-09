import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';

void main() {
  setUpAll(() async {
    await AppEnv.initialize(
      overrides: {
        'APP_ENV': 'development',
        'API_BASE_URL':
            'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/',
        'S3_SIGNING_API_BASE_URL': 'https://uploader.workinsight.net/api/',
      },
      loadFiles: false,
    );
  });

  const user = AuthUser(
    id: 'portal-user',
    email: 'user@example.test',
    displayName: 'Test User',
    token: 'workinsight-test-token',
  );
  final pngBytes = Uint8List.fromList([137, 80, 78, 71]);
  final takenAt = DateTime.utc(2026, 12, 1, 10);
  const screenshotId = 'c29cd4ee-0387-4e51-9223-1625d812e7e6';

  http.Response jsonResponse(Map<String, Object?> value, {int status = 200}) =>
      http.Response(
        jsonEncode(value),
        status,
        headers: {'content-type': 'application/json'},
      );

  Map<String, Object?> signerResponse() => {
    'uploadUrl': 'https://storage.example.test/upload?signature=private',
    'objectKey': 'users/uportal-user/2026-12-01/screenshot-1.png',
    'downloadUrl': 'https://storage.example.test/download?signature=private',
    'requiredHeaders': {
      'Content-Type': 'image/png',
      'x-amz-meta-test': 'value',
    },
  };

  test('attendance includes activity only when nonempty', () async {
    final bodies = <Map<String, dynamic>>[];
    final api = TrackerApiController(
      client: MockClient((request) async {
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response('{}', 200);
      }),
    );
    final from = DateTime.utc(2026, 1, 1);
    final to = from.add(const Duration(seconds: 10));
    const activity = <Map<String, Object?>>[
      {'appName': 'A', 'appId': 'a', 'windowTitle': null, 'durationSec': 5},
    ];
    for (final list in [<Map<String, Object?>>[], activity]) {
      await api.syncAttendance(
        user: user,
        sessionId: 'section',
        startedAt: from,
        endedAt: to,
        idleMs: 100,
        pausedMs: 200,
        projectId: 'project',
        note: 'note',
        activity: list,
      );
    }
    expect(bodies.first, {
      'id': 'section',
      'employmentId': user.id,
      'from': from.millisecondsSinceEpoch ~/ 1000,
      'to': to.millisecondsSinceEpoch ~/ 1000,
      'idleMs': 100,
      'pausedMs': 200,
      'projectId': 'project',
      'note': 'note',
    });
    expect(bodies.last, {...bodies.first, 'activity': activity});
    api.close();
  });

  test('signs, uploads with returned headers, then saves metadata', () async {
    final requests = <http.BaseRequest>[];
    final controller = TrackerApiController(
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/v1/screenshots/meta')) {
          expect(request.headers['authorization'], 'Bearer ${user.token}');
          expect(request.headers.containsKey('x-backend-user-id'), isFalse);
          final body = jsonDecode(request.body) as Map;
          expect(body.keys.toSet(), {
            'screenshotId',
            'takenAt',
            'takenDay',
            'contentType',
            'contentLength',
          });
          expect(body['screenshotId'], screenshotId);
          expect(body['contentLength'], pngBytes.length);
          return jsonResponse(signerResponse());
        }
        if (request.url.host == 'storage.example.test') {
          expect(request.method, 'PUT');
          expect(request.headers, {
            'Content-Type': 'image/png',
            'x-amz-meta-test': 'value',
          });
          expect(request.bodyBytes, pngBytes);
          return http.Response('', 200);
        }
        expect(
          request.url.path.endsWith('/tracker/screenshots/metadata'),
          isTrue,
        );
        final body = jsonDecode(request.body) as Map;
        expect(body, {
          'id': screenshotId,
          'session_id': 'session-1',
          'object_key': 'users/uportal-user/2026-12-01/screenshot-1.png',
          's3_url': 'https://storage.example.test/download?signature=private',
          'taken_at': takenAt.toIso8601String(),
          'taken_day': '2026-12-01',
          'display_index': 2,
          'byte_size': pngBytes.length,
        });
        expect(
          body['id'],
          matches(RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$')),
        );
        expect(body['taken_day'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
        expect(Uri.parse(body['s3_url'] as String).scheme, 'https');
        expect((body['s3_url'] as String).length, lessThan(5000));
        expect(body['display_index'], isA<int>());
        expect(body['byte_size'], isA<int>());
        return jsonResponse({'ok': true});
      }),
    );

    final result = await controller.uploadScreenshotToS3(
      user: user,
      screenshotId: screenshotId,
      sessionId: 'session-1',
      takenAt: takenAt,
      takenDay: '2026-12-01',
      pngBytes: pngBytes,
      displayIndex: 2,
    );

    expect(result?.objectKey, 'users/uportal-user/2026-12-01/screenshot-1.png');
    expect(requests.map((request) => request.method), ['POST', 'PUT', 'POST']);
    controller.close();
  });

  test('signer 401 raises the typed unauthorized exception', () async {
    final controller = TrackerApiController(
      client: MockClient((_) async => http.Response('', 401)),
    );
    await expectLater(
      controller.uploadScreenshotToS3(
        user: user,
        screenshotId: 'screenshot-401',
        sessionId: 'session-1',
        takenAt: takenAt,
        takenDay: '2026-12-01',
        pngBytes: pngBytes,
      ),
      throwsA(isA<ScreenshotUploaderUnauthorizedException>()),
    );
    controller.close();
  });

  test('S3 PUT failure does not save metadata', () async {
    var metadataCalls = 0;
    final controller = TrackerApiController(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/v1/screenshots/meta')) {
          return jsonResponse(signerResponse());
        }
        if (request.url.host == 'storage.example.test') {
          return http.Response('', 500);
        }
        metadataCalls++;
        return jsonResponse({'ok': true});
      }),
    );
    await expectLater(
      controller.uploadScreenshotToS3(
        user: user,
        screenshotId: 'screenshot-s3-fail',
        sessionId: 'session-1',
        takenAt: takenAt,
        takenDay: '2026-12-01',
        pngBytes: pngBytes,
      ),
      throwsA(isA<Exception>()),
    );
    expect(metadataCalls, 0);
    controller.close();
  });

  test('metadata retry after PUT sends metadata only', () async {
    var signerCalls = 0;
    var putCalls = 0;
    var metadataCalls = 0;
    var urlCalls = 0;
    String? savedObjectKey;
    final controller = TrackerApiController(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/v1/screenshots/meta')) {
          signerCalls++;
          return jsonResponse(signerResponse());
        }
        if (request.url.path.endsWith('/v1/screenshots/url')) {
          urlCalls++;
          return jsonResponse({
            'url': 'https://storage.example.test/fresh?signature=new',
          });
        }
        if (request.url.host == 'storage.example.test') {
          putCalls++;
          return http.Response('', 200);
        }
        metadataCalls++;
        if (metadataCalls == 1) return http.Response('', 500);
        return jsonResponse({'ok': true});
      }),
    );
    await expectLater(
      controller.uploadScreenshotToS3(
        user: user,
        screenshotId: 'screenshot-retry',
        sessionId: 'session-1',
        takenAt: takenAt,
        takenDay: '2026-12-01',
        pngBytes: pngBytes,
        onObjectUploaded: (key) async => savedObjectKey = key,
      ),
      throwsA(isA<Exception>()),
    );
    expect(savedObjectKey, 'users/uportal-user/2026-12-01/screenshot-1.png');

    final freshUrl = await controller.getScreenshotUrl(
      user: user,
      objectKey: savedObjectKey!,
    );
    await controller.saveScreenshotMetadata(
      user: user,
      screenshotId: 'screenshot-retry',
      sessionId: 'session-1',
      takenAt: takenAt,
      takenDay: '2026-12-01',
      objectKey: savedObjectKey!,
      s3Url: freshUrl,
      byteSize: pngBytes.length,
      displayIndex: 0,
    );

    expect(signerCalls, 1);
    expect(urlCalls, 1);
    expect(putCalls, 1);
    expect(metadataCalls, 2);
    controller.close();
  });

  test(
    'missing signer download URL fetches a viewing link after PUT',
    () async {
      final calls = <String>[];
      final controller = TrackerApiController(
        client: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          if (request.url.path.endsWith('/v1/screenshots/meta')) {
            return jsonResponse(signerResponse()..remove('downloadUrl'));
          }
          if (request.url.host == 'storage.example.test') {
            return http.Response('', 200);
          }
          if (request.url.path.endsWith('/v1/screenshots/url')) {
            return jsonResponse({
              'url': 'https://storage.example.test/fresh?signature=new',
            });
          }
          expect(
            (jsonDecode(request.body) as Map)['s3_url'],
            'https://storage.example.test/fresh?signature=new',
          );
          return jsonResponse({'ok': true});
        }),
      );
      await controller.uploadScreenshotToS3(
        user: user,
        screenshotId: screenshotId,
        sessionId: 'session-1',
        takenAt: takenAt,
        takenDay: '2026-12-01',
        pngBytes: pngBytes,
      );
      expect(calls.map((call) => call.split(' ').first), [
        'POST',
        'PUT',
        'GET',
        'POST',
      ]);
      controller.close();
    },
  );

  test('missing or invalid viewing links never reach the PHP API', () async {
    var calls = 0;
    final controller = TrackerApiController(
      client: MockClient((_) async {
        calls++;
        return jsonResponse({});
      }),
    );
    for (final url in [
      '',
      'http://example.test/x',
      'https:///missing-host',
      'https://example.test/${'x' * 5000}',
    ]) {
      await expectLater(
        controller.saveScreenshotMetadata(
          user: user,
          screenshotId: screenshotId,
          sessionId: 'session-1',
          takenAt: takenAt,
          takenDay: '2026-12-01',
          objectKey: 'key',
          s3Url: url,
          byteSize: 4,
          displayIndex: 0,
        ),
        throwsA(isA<ScreenshotInvalidUrlException>()),
      );
    }
    expect(calls, 0);
    controller.close();
  });

  test('missing token skips upload without making requests', () async {
    var calls = 0;
    final controller = TrackerApiController(
      client: MockClient((_) async {
        calls++;
        return jsonResponse({});
      }),
    );
    final result = await controller.uploadScreenshotToS3(
      user: const AuthUser(
        id: 'local-user',
        email: 'local@example.test',
        displayName: 'Local User',
        isLocalDev: true,
      ),
      screenshotId: 'local-screenshot',
      sessionId: 'session-1',
      takenAt: takenAt,
      takenDay: '2026-12-01',
      pngBytes: pngBytes,
    );
    expect(result, isNull);
    expect(calls, 0);
    controller.close();
  });

  test('expired screenshot links can be refreshed from object key', () async {
    final controller = TrackerApiController(
      client: MockClient((request) async {
        expect(request.url.path.endsWith('/v1/screenshots/url'), isTrue);
        expect(
          request.url.queryParameters['objectKey'],
          'users/uportal-user/2026-12-01/screenshot-1.png',
        );
        expect(request.headers['authorization'], 'Bearer ${user.token}');
        expect(request.headers.containsKey('x-backend-user-id'), isFalse);
        return jsonResponse({
          'url': 'https://storage.example.test/fresh?signature=new',
        });
      }),
    );
    final url = await controller.getScreenshotUrl(
      user: user,
      objectKey: 'users/uportal-user/2026-12-01/screenshot-1.png',
    );
    expect(url, 'https://storage.example.test/fresh?signature=new');
    controller.close();
  });
}
