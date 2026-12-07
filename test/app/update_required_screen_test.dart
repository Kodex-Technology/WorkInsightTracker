import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/core/theme/witrack_theme.dart';
import 'package:witrack/data/app_update/app_update_service.dart';
import 'package:witrack/features/update/update_required_screen.dart';

class _UpdateController extends AppUpdateController {
  int checks = 0;

  @override
  AppUpdateState build() => const AppUpdateState(
    installedVersion: '0.1',
    requiredVersion: '1.0',
    shouldBlock: true,
  );

  @override
  Future<void> checkNow() async {
    checks++;
  }
}

void main() {
  setUpAll(() async {
    await AppEnv.initialize(
      overrides: {
        'API_BASE_URL': 'https://api.example.test/api/',
        'S3_SIGNING_API_BASE_URL': 'https://signer.example.test/api/',
        'APP_DOWNLOAD_URL': 'https://portal.example.test/',
      },
      loadFiles: false,
    );
  });

  for (final dark in [true, false]) {
    testWidgets(
      'update screen remains usable in ${dark ? 'dark' : 'light'} mode',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 500));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final controller = _UpdateController();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appUpdateControllerProvider.overrideWith(() => controller),
            ],
            child: MaterialApp(
              theme: dark ? WitrackTheme.dark() : WitrackTheme.light(),
              home: const UpdateRequiredScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('A fresh update is ready'), findsOneWidget);
        expect(find.text('0.1'), findsOneWidget);
        expect(find.text('1.0'), findsOneWidget);
        expect(find.text('Download update'), findsOneWidget);
        expect(find.text('Quit'), findsOneWidget);
        await tester.ensureVisible(find.text('Check again'));
        await tester.tap(find.text('Check again'));
        expect(controller.checks, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
