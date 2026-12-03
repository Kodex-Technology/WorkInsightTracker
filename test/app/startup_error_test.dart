import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/main.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';
import 'package:flutter/widgets.dart';

void main() {
  testWidgets('runtime uploader unauthorized logs without replacing the app', (
    tester,
  ) async {
    var fatalCalls = 0;
    final logs = <String>[];
    final reporter = AppErrorReporter(
      onStartupFailure: (_, _) => fatalCalls++,
      writeLog: (message, stack) {
        logs.add(message);
        return 'test.log';
      },
    );
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('Tracking continues'),
      ),
    );
    reporter.markRunning();
    reporter.report(
      const ScreenshotUploaderUnauthorizedException(),
      StackTrace.current,
    );
    expect(find.text('Tracking continues'), findsOneWidget);
    expect(find.byType(StartupErrorApp), findsNothing);
    expect(fatalCalls, 0);
    expect(logs, hasLength(1));
  });

  test('startup failure invokes fatal boundary once', () {
    var fatalCalls = 0;
    final reporter = AppErrorReporter(
      onStartupFailure: (_, _) => fatalCalls++,
      writeLog: (_, _) => 'test.log',
    );
    reporter.report(StateError('Missing config'), StackTrace.current);
    reporter.report(StateError('Second failure'), StackTrace.current);
    expect(fatalCalls, 1);
    expect(reporter.failed, isTrue);
  });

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
