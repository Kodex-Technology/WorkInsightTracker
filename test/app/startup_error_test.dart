import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/main.dart';

void main() {
  testWidgets('missing release config renders without providers', (
    tester,
  ) async {
    Object? failure;
    try {
      await AppEnv.initialize(loadFiles: false);
    } on StateError catch (error) {
      failure = error;
    }
    expect(failure, isA<StateError>());
    await tester.pumpWidget(
      StartupErrorApp(
        message: startupErrorMessage(failure!),
        logLocation: '/tmp/witrack-startup.log',
      ),
    );
    expect(find.text('WorkInsight Tracker'), findsOneWidget);
    expect(find.textContaining('Missing API_BASE_URL'), findsOneWidget);
    expect(find.text('Logs: /tmp/witrack-startup.log'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('startup diagnostics remove credential-bearing error details', () {
    final message = startupErrorMessage(
      StateError(
        'Request https://user:pass@example.com/path?token=hidden '
        'Bearer hidden-token password="two words" access_token=another-secret',
      ),
    );
    expect(message, contains('Bad state: Request'));
    for (final secret in [
      'user:pass',
      'hidden',
      'two words',
      'another-secret',
    ]) {
      expect(message, isNot(contains(secret)));
    }
  });
}
