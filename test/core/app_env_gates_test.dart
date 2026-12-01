import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/core/config/app_env.dart';

void main() {
  test('default development enables local auth and disables Google', () {
    expect(AppEnv.isDevelopment, isTrue);
    expect(AppEnv.allowLocalDevAuth, isTrue);
    expect(AppEnv.enableGoogleAuth, isFalse);
  });

  test(
    'API URL uses build configuration unless a runtime file overrides it',
    () async {
      final originalDirectory = Directory.current;
      final temporaryDirectory = await Directory.systemTemp.createTemp(
        'witrack_env_test_',
      );
      addTearDown(() async {
        Directory.current = originalDirectory;
        await temporaryDirectory.delete(recursive: true);
      });
      Directory.current = temporaryDirectory;

      await AppEnv.initialize();
      expect(
        AppEnv.apiBaseUrl,
        const String.fromEnvironment(
          'API_BASE_URL',
          defaultValue: 'http://127.0.0.1:8787/api/',
        ),
      );

      await File('.env')
          .writeAsString('API_BASE_URL=https://demo.workinsight.net/api/\n');
      await AppEnv.initialize();
      expect(
        AppEnv.apiUri('tracker/generate-token').toString(),
        'https://demo.workinsight.net/api/tracker/generate-token',
      );

      await File('.env').writeAsString('''
    APP_ENV=production
    API_BASE_URL=http://demo.workinsight.net/api/
    S3_SIGNING_API_BASE_URL=https://uploader.workinsight.net/api/
    ''');
      await expectLater(AppEnv.initialize(), throwsA(isA<StateError>()));

      await File('.env').writeAsString('''
    APP_ENV=production
    API_BASE_URL=https://demo.workinsight.net/api/
    S3_SIGNING_API_BASE_URL=https://uploader.workinsight.net/api/
    ''');
      await AppEnv.initialize();
      expect(AppEnv.isProduction, isTrue);
      expect(AppEnv.s3SigningApiUri('v1/screenshots/meta').scheme, 'https');
    },
  );
}
