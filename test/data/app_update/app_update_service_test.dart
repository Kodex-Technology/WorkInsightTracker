import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/app_update/app_update_service.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/providers.dart';
import 'package:witrack/features/auth/auth_controller.dart';

const _user = AuthUser(
  id: 'user-id',
  email: 'person@example.test',
  displayName: 'Person',
  token: 'test-secret-token',
);

class _TestAuthController extends AuthController {
  @override
  AuthState build() => const AuthState(isLoading: false);

  void signIn() => state = const AuthState(user: _user, isLoading: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<SharedPreferences> preferences() => SharedPreferences.getInstance();

  test(
    'override enables debug enforcement but never replaces release version',
    () {
      expect(effectiveAppVersion('2.0.0', '0.0.1', isRelease: false), '0.0.1');
      expect(enforceAppUpdate('0.0.1', isRelease: false), isTrue);
      expect(enforceAppUpdate(null, isRelease: false), isFalse);
      expect(effectiveAppVersion('2.0.0', '0.0.1', isRelease: true), '2.0.0');
      expect(enforceAppUpdate('0.0.1', isRelease: true), isTrue);
    },
  );

  test('parses Windows and macOS platform entries; sends auth only when signed in', () async {
    final prefs = await preferences();
    final requests = <http.Request>[];
    final service = AppUpdateService(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode({
            'success': true,
            'data': [
              {'platform': 'window', 'app_version': '2.0'},
              {'platform': 'mac', 'app_version': '3.0'},
            ],
          }),
          200,
        );
      }),
      preferences: prefs,
      installedVersion: '1.0.0',
      platform: 'window',
      endpoint: () => Uri.https('api.example.test', '/tracker/app-details'),
      enforce: true,
    );

    final windows = await service.check(_user);
    expect(windows.requiredVersion, '2.0');
    expect(windows.shouldBlock, isTrue);
    expect(requests.single.method, 'POST');
    expect(requests.single.body, isEmpty);
    expect(requests.single.url.path, '/tracker/app-details');
    expect(
      requests.single.headers['authorization'],
      'Bearer test-secret-token',
    );

    final mac = AppUpdateService(
      client: MockClient(
        (_) async => http.Response(
          '{"success":true,"data":[{"platform":"darwin","app_version":"1.0"}]}',
          200,
        ),
      ),
      preferences: prefs,
      installedVersion: '1.0',
      platform: 'mac',
      endpoint: () => Uri.https('api.example.test', '/tracker/app-details'),
      enforce: true,
    );
    expect((await mac.check(null)).shouldBlock, isFalse);
  });

  test(
    'fails open for HTTP, malformed JSON, missing platform, and network errors',
    () async {
      final responses = <Future<http.Response> Function()>[
        () async => http.Response('{}', 401),
        () async => http.Response('{}', 403),
        () async => http.Response('{}', 500),
        () async => http.Response('{invalid', 200),
        () async => http.Response('{"success":true,"data":[]}', 200),
        () => Future<http.Response>.error(http.ClientException('offline')),
      ];
      for (final response in responses) {
        final prefs = await preferences();
        final service = AppUpdateService(
          client: MockClient((_) => response()),
          preferences: prefs,
          installedVersion: '1.0.0',
          platform: 'mac',
          endpoint: () => Uri.https('api.example.test', '/tracker/app-details'),
          enforce: true,
        );
        final state = await service.check(null);
        expect(state.shouldBlock, isFalse);
        expect(state.requiredVersion, isNull);
      }
    },
  );

  test('offline cache continues enforcing a higher required version', () async {
    final prefs = await preferences();
    await prefs.setString('app_update.required_version.mac', '2.0');
    final service = AppUpdateService(
      client: MockClient(
        (_) => Future<http.Response>.error(http.ClientException('offline')),
      ),
      preferences: prefs,
      installedVersion: '1.9.9',
      platform: 'mac',
      endpoint: () => Uri.https('api.example.test', '/tracker/app-details'),
      enforce: true,
    );

    final state = await service.check(null);
    expect(state.source, 'cache');
    expect(state.requiredVersion, '2.0');
    expect(state.shouldBlock, isTrue);
  });

  test('newer installed versions are allowed', () async {
    final prefs = await preferences();
    final service = AppUpdateService(
      client: MockClient(
        (_) async => http.Response(
          '{"success":true,"data":[{"platform":"windows","app_version":"1.0"}]}',
          200,
        ),
      ),
      preferences: prefs,
      installedVersion: '1.0.1',
      platform: 'window',
      endpoint: () => Uri.https('api.example.test', '/tracker/app-details'),
      enforce: true,
    );
    expect((await service.check(null)).shouldBlock, isFalse);
  });

  testWidgets('sign-in during a version check retries with the new token', (
    tester,
  ) async {
    await AppEnv.initialize(
      overrides: {
        'API_BASE_URL': 'https://api.example.test/api/',
        'S3_SIGNING_API_BASE_URL': 'https://signer.example.test/api/',
        'APP_VERSION_OVERRIDE': '0.1',
      },
      loadFiles: false,
    );
    final prefs = await preferences();
    final firstResponse = Completer<http.Response>();
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (requests.length == 1) return firstResponse.future;
      return http.Response(
        '{"success":true,"data":[{"platform":"mac","app_version":"1.0"},{"platform":"window","app_version":"1.0"}]}',
        200,
      );
    });
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appUpdateHttpClientProvider.overrideWithValue(client),
        installedAppVersionProvider.overrideWithValue('0.1'),
        authControllerProvider.overrideWith(_TestAuthController.new),
      ],
    );
    addTearDown(() {
      container.dispose();
      client.close();
    });

    container.read(appUpdateControllerProvider);
    await tester.pump();
    expect(requests, hasLength(1));
    expect(requests.first.method, 'POST');
    expect(requests.first.headers.containsKey('authorization'), isFalse);

    (container.read(authControllerProvider.notifier) as _TestAuthController)
        .signIn();
    firstResponse.complete(http.Response('{}', 401));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }

    expect(requests, hasLength(2));
    expect(requests.last.method, 'POST');
    expect(requests.last.headers['authorization'], 'Bearer test-secret-token');
    final result = container.read(appUpdateControllerProvider);
    expect(result.requiredVersion, '1.0');
    expect(result.shouldBlock, isTrue);
    expect(result.isChecking, isFalse);
  });
}
