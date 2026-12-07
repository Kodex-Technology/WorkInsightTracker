import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:witrack/app/witrack_app.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/core/config/feature_prefs_repair.dart';
import 'package:witrack/data/app_update/app_update_service.dart';
import 'package:witrack/data/providers.dart';

void main() {
  Zone? applicationZone;
  final reporter = AppErrorReporter(
    onStartupFailure: (message, logLocation) {
      applicationZone?.run(() {
        scheduleMicrotask(() {
          runApp(StartupErrorApp(message: message, logLocation: logLocation));
        });
      });
    },
  );

  runZonedGuarded(() async {
    applicationZone = Zone.current;
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      reporter.report(details.exception, details.stack ?? StackTrace.current);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      reporter.report(error, stack);
      return true;
    };
    if (kReleaseMode) {
      ErrorWidget.builder = (details) => const RuntimeErrorBox();
    }
    await AppEnv.initialize();
    // Only hosts: no paths, credentials, query strings, or tokens.
    // ignore: avoid_print
    print(
      '[witrack.startup] APP_ENV=${AppEnv.current.name} '
      'API_BASE_URL host=${Uri.parse(AppEnv.apiBaseUrl).host} '
      'S3_SIGNING_API_BASE_URL host=${Uri.parse(AppEnv.s3SigningApiBaseUrl).host}',
    );
    final prefs = await SharedPreferences.getInstance();
    final packageInfo = await PackageInfo.fromPlatform();
    final installedVersion = effectiveAppVersion(
      packageInfo.version,
      AppEnv.appVersionOverride,
      isRelease: kReleaseMode,
    );
    // ignore: avoid_print
    print(
      '[witrack.startup] app_version=$installedVersion '
      'build=${packageInfo.buildNumber}',
    );
    await repairFeaturePrefsIfMassDisabled(prefs);
    if (reporter.failed) return;

    WidgetsBinding.instance.addPostFrameCallback((_) => reporter.markRunning());

    runApp(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          installedAppVersionProvider.overrideWithValue(installedVersion),
        ],
        child: const WitrackApp(),
      ),
    );
  }, reporter.report);
}

class AppErrorReporter {
  AppErrorReporter({
    required this.onStartupFailure,
    this.writeLog = _writeStartupError,
  });
  final void Function(String message, String logLocation) onStartupFailure;
  final String Function(String message, StackTrace stack) writeLog;
  bool _running = false;
  bool failed = false;

  void markRunning() => _running = true;

  void report(Object error, StackTrace stack) {
    final message = startupErrorMessage(error);
    final location = writeLog(message, stack);
    if (_running || failed) return;
    failed = true;
    onStartupFailure(message, location);
  }
}

class RuntimeErrorBox extends StatelessWidget {
  const RuntimeErrorBox({super.key});
  @override
  Widget build(BuildContext context) => const Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: Color(0xFF333333),
      child: Padding(
        padding: EdgeInsets.all(12),
        child: Text(
          'This view is temporarily unavailable.',
          style: TextStyle(color: Color(0xFFFFFFFF), fontSize: 13),
        ),
      ),
    ),
  );
}

String startupErrorMessage(Object error) => error
    .toString()
    .replaceAll(
      RegExp(r'https?://[^\s"<>]+', caseSensitive: false),
      '[redacted URL]',
    )
    .replaceAll(
      RegExp(r'Bearer\s+[^\s,;]+', caseSensitive: false),
      'Bearer [redacted]',
    )
    .replaceAllMapped(
      RegExp(
        r'''["']?(?:\w*(?:secret|password|token|private|access_key|api_key)\w*|authorization)["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,;}]+)''',
        caseSensitive: false,
      ),
      (match) => '${match[0]!.split(RegExp('[:=]')).first}=[redacted]',
    );

String get _startupLogPath {
  final home = Platform.environment['HOME'];
  return Platform.isMacOS && home != null
      ? '$home/Library/Logs/WorkInsightTracker/startup.log'
      : '${Directory.systemTemp.path}${Platform.pathSeparator}witrack-startup.log';
}

String _writeStartupError(String message, StackTrace stack) {
  final entry =
      '${DateTime.now().toUtc().toIso8601String()} '
      '[witrack.error] $message\n${startupErrorMessage(stack)}\n';
  // ignore: avoid_print
  print(entry);
  try {
    final file = File(_startupLogPath);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry, mode: FileMode.append, flush: true);
    return file.path;
  } on FileSystemException {
    // ignore: avoid_print
    print(
      '[witrack.startup] Could not write startup log; use terminal output.',
    );
    return 'Console.app: filter by process WorkInsight Tracker, or launch from Terminal.';
  }
}

class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({
    required this.message,
    required this.logLocation,
    super.key,
  });

  final String message;
  final String logLocation;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(useMaterial3: true),
    home: Scaffold(
      backgroundColor: const Color(0xFF071521),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'WorkInsight Tracker',
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'The app encountered an error. Please restart it.',
                  ),
                  const SizedBox(height: 12),
                  SelectableText(message),
                  const SizedBox(height: 24),
                  SelectableText('Logs: $logLocation'),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
