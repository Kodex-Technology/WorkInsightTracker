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
          expect(body['screenshotId'], 'screenshot-1');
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
          'id': 'screenshot-1',
          'session_id': 'session-1',
          'taken_at': takenAt.toIso8601String(),
          'display_index': 2,
          'object_key': 'users/uportal-user/2026-12-01/screenshot-1.png',
          'byte_size': pngBytes.length,
        });
        expect(body.containsKey('s3_url'), isFalse);
        return jsonResponse({'ok': true});
      }),
    );

    final result = await controller.uploadScreenshotToS3(
      user: user,
      screenshotId: 'screenshot-1',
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
    String? savedObjectKey;
    final controller = TrackerApiController(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/v1/screenshots/meta')) {
          signerCalls++;
          return jsonResponse(signerResponse());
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

    await controller.saveScreenshotMetadata(
      user: user,
      screenshotId: 'screenshot-retry',
      sessionId: 'session-1',
      takenAt: takenAt,
      objectKey: savedObjectKey!,
      byteSize: pngBytes.length,
      displayIndex: 0,
    );

    expect(signerCalls, 1);
    expect(putCalls, 1);
    expect(metadataCalls, 2);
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
