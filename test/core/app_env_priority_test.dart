import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/core/config/app_env.dart';

void main() {
  test(
    'runtime file takes priority; absent file uses compiled config',
    () async {
      const compiledApi = String.fromEnvironment('API_BASE_URL');
      const compiledSigning = String.fromEnvironment('S3_SIGNING_API_BASE_URL');
      const environment = String.fromEnvironment('APP_ENV');
      final previousDirectory = Directory.current;
      final temporaryDirectory = Directory.systemTemp.createTempSync(
        'app-env-',
      );
      try {
        Directory.current = temporaryDirectory;
        final file = File(
          environment == 'production' ? '.env.production' : '.env',
        );
        await file.writeAsString(
          'APP_ENV=production\n'
          'API_BASE_URL=https://file-api.example.com/api/\n'
          'S3_SIGNING_API_BASE_URL=https://file-upload.example.com/api/\n',
        );
        await AppEnv.initialize();
        expect(AppEnv.apiBaseUrl, 'https://file-api.example.com/api/');
        expect(
          AppEnv.s3SigningApiBaseUrl,
          'https://file-upload.example.com/api/',
        );
        await file.delete();
        if (compiledApi.isNotEmpty && compiledSigning.isNotEmpty) {
          await AppEnv.initialize();
          expect(AppEnv.apiBaseUrl, compiledApi);
          expect(AppEnv.s3SigningApiBaseUrl, compiledSigning);
        } else {
          await expectLater(AppEnv.initialize(), throwsA(isA<StateError>()));
        }
      } finally {
        Directory.current = previousDirectory;
        temporaryDirectory.deleteSync(recursive: true);
      }
    },
  );
}
