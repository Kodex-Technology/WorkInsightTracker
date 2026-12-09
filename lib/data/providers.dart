import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:witrack/data/auth/auth_repository.dart';
import 'package:witrack/features/auth/auth_controller.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/projects/project_repository.dart';
import 'package:witrack/data/screenshots/screenshot_store.dart';
import 'package:witrack/data/settings/settings_repository.dart';
import 'package:witrack/data/tracking/session_repository.dart';
import 'package:witrack/data/tracking/attendance_outbox_repository.dart';
import 'package:witrack/data/tracking/attendance_outbox_worker.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';
import 'package:witrack/platform/method_channel_tracking_engine.dart';
import 'package:witrack/platform/tracking_engine.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('SharedPreferences must be overridden in main()');
});

final appUpdateHttpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(sharedPreferencesProvider),
  );
});

final sessionRepositoryProvider = Provider<SessionRepository>((ref) {
  return SessionRepository(ref.watch(appDatabaseProvider));
});

final attendanceOutboxRepositoryProvider = Provider<AttendanceOutboxRepository>(
  (ref) {
    return AttendanceOutboxRepository(ref.watch(appDatabaseProvider));
  },
);

final attendanceOutboxWorkerProvider = Provider<AttendanceOutboxWorker>((ref) {
  final worker = AttendanceOutboxWorker(
    repository: ref.watch(attendanceOutboxRepositoryProvider),
    api: ref.watch(trackerApiControllerProvider),
    currentUser: () => ref.read(authControllerProvider).user,
    collectWindowTitles: () async =>
        (await ref.read(settingsRepositoryProvider).load()).collectWindowTitles,
  );
  ref.onDispose(worker.dispose);
  return worker;
});

final attendanceOutboxStartupProvider = Provider<Future<void>>((ref) {
  final worker = ref.watch(attendanceOutboxWorkerProvider);
  return worker
      .recoverInterruptedSections()
      .then<void>((count) {
        if (count > 0) {
          debugPrint(
            '[witrack.attendance] recovered interrupted sections=$count',
          );
        }
        return worker.syncPending();
      })
      .catchError((Object error, StackTrace stack) {
        debugPrint(
          '[witrack.attendance] startup recovery failed '
          'errorType=${error.runtimeType}',
        );
      });
});

final projectRepositoryProvider = Provider<ProjectRepository>((ref) {
  return ProjectRepository(ref.watch(appDatabaseProvider));
});

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return SettingsRepository(ref.watch(appDatabaseProvider));
});

final screenshotStoreProvider = Provider<ScreenshotStore>((ref) {
  return ScreenshotStore(ref.watch(appDatabaseProvider));
});

final trackingEngineProvider = Provider<TrackingEngine>((ref) {
  final engine = MethodChannelTrackingEngine();
  ref.onDispose(engine.dispose);
  return engine;
});

final trackerApiControllerProvider = Provider<TrackerApiController>((ref) {
  final controller = TrackerApiController();
  ref.onDispose(controller.close);
  return controller;
});
