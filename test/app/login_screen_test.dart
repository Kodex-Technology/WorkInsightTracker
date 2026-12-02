import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/features/auth/auth_controller.dart';
import 'package:witrack/features/auth/login_screen.dart';

class _PortalAuthController extends AuthController {
  int portalLoginRequests = 0;

  @override
  AuthState build() => const AuthState(isLoading: false);

  @override
  Future<void> signInWithPortal() async {
    portalLoginRequests++;
  }
}

void main() {
  for (final environment in ['development', 'production']) {
    testWidgets('$environment login offers the real portal flow', (
      tester,
    ) async {
      await AppEnv.initialize(
        overrides: {
          'APP_ENV': environment,
          'API_BASE_URL': 'https://api.example.com/api/',
          'S3_SIGNING_API_BASE_URL': 'https://uploads.example.com/api/',
        },
        loadFiles: false,
      );
      final controller = _PortalAuthController();
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [authControllerProvider.overrideWith(() => controller)],
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Login With Portal'), findsOneWidget);
      expect(
        find.text('Fail closed: configure a production identity provider.'),
        findsNothing,
      );
      await tester.tap(find.text('Login With Portal'));
      await tester.pump();
      expect(controller.portalLoginRequests, 1);
    });
  }
}
