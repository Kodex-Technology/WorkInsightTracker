import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/core/config/app_env.dart';

void main() {
  test('default development enables local auth and disables Google', () {
    expect(AppEnv.isDevelopment, isTrue);
    expect(AppEnv.allowLocalDevAuth, isTrue);
    expect(AppEnv.enableGoogleAuth, isFalse);
  });

  test(
    'API URLs must be configured and production URLs must use HTTPS',
    () async {
      await expectLater(
        AppEnv.initialize(
          overrides: {'APP_ENV': 'development'},
          loadFiles: false,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('API_BASE_URL'),
          ),
        ),
      );
      await expectLater(
        AppEnv.initialize(
          overrides: {
            'APP_ENV': 'development',
            'API_BASE_URL':
                'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/',
          },
          loadFiles: false,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('S3_SIGNING_API_BASE_URL'),
          ),
        ),
      );

      await AppEnv.initialize(
        overrides: {
          'APP_ENV': 'development',
          'API_BASE_URL':
              'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/',
          'S3_SIGNING_API_BASE_URL': 'https://uploader.workinsight.net/api/',
        },
        loadFiles: false,
      );
      expect(
        AppEnv.apiBaseUrl,
        'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/',
      );
      expect(
        AppEnv.apiUri('tracker/generate-token').toString(),
        'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/tracker/generate-token',
      );

      await expectLater(
        AppEnv.initialize(
          overrides: {
            'APP_ENV': 'production',
            'API_BASE_URL':
                'http://dev.kodextech.com/WorkInsight-Backend-PHP/api/',
            'S3_SIGNING_API_BASE_URL': 'https://uploader.workinsight.net/api/',
          },
          loadFiles: false,
        ),
        throwsA(isA<StateError>()),
      );

      await AppEnv.initialize(
        overrides: {
          'APP_ENV': 'production',
          'API_BASE_URL':
              'https://dev.kodextech.com/WorkInsight-Backend-PHP/api/',
          'S3_SIGNING_API_BASE_URL': 'https://uploader.workinsight.net/api/',
        },
        loadFiles: false,
      );
      expect(AppEnv.isProduction, isTrue);
      expect(AppEnv.s3SigningApiUri('v1/screenshots/meta').scheme, 'https');
    },
  );
}
