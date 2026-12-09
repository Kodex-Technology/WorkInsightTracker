import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/tracking/attendance_outbox_repository.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';

class AttendanceOutboxWorker {
  AttendanceOutboxWorker({
    required this._repository,
    required this._api,
    required this._currentUser,
    this.collectWindowTitles,
  });

  final AttendanceOutboxRepository _repository;
  final TrackerApiController _api;
  final AuthUser? Function() _currentUser;
  final Future<bool> Function()? collectWindowTitles;
  Future<void>? _running;
  Timer? _retryTimer;
  int _failures = 0;
  bool _pausedForAuth = false;
  bool _disposed = false;
  bool _rerunRequested = false;

  Future<void> syncPending({bool afterLogin = false, bool force = false}) {
    if (_disposed) return Future<void>.value();
    if (afterLogin) {
      _pausedForAuth = false;
      _retryTimer?.cancel();
      _retryTimer = null;
    }
    if (_pausedForAuth) return Future<void>.value();
    if (_retryTimer != null && !force) return Future<void>.value();
    if (force) {
      _retryTimer?.cancel();
      _retryTimer = null;
    }
    final running = _running;
    if (running != null) {
      _rerunRequested = true;
      return running;
    }
    final work = _run().catchError((Object error, StackTrace stack) {
      _log('worker failed errorType=${error.runtimeType}');
    });
    _running = work;
    return work.whenComplete(() {
      if (!identical(_running, work)) return;
      _running = null;
      if (_rerunRequested) {
        _rerunRequested = false;
        unawaited(syncPending());
      }
    });
  }

  Future<bool> syncBeforeScreenshot(
    String sectionId, {
    required DateTime capturedAt,
    required DateTime now,
  }) async {
    Future<bool> canProceed() async {
      final row = await _repository.getSection(sectionId);
      final user = _currentUser();
      if (!AppEnv.enableAttendanceIntegration ||
          _disposed ||
          _pausedForAuth ||
          user?.token?.isNotEmpty != true ||
          row == null ||
          row.userId != user!.id ||
          row.status == 'rejected' ||
          row.syncedTo != null) {
        return true;
      }
      if (now.difference(capturedAt) >= const Duration(minutes: 10)) {
        _log('screenshot gate expired id=$sectionId after=10m');
        return true;
      }
      return false;
    }

    if (await canProceed()) return true;
    try {
      await syncPending().timeout(const Duration(seconds: 10));
    } on TimeoutException {
      _log('screenshot gate sync timed out id=$sectionId');
    }
    return canProceed();
  }

  Future<int> recoverInterruptedSections() =>
      _repository.closeInterruptedSections();

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
  }

  Future<void> _run() async {
    if (!AppEnv.enableAttendanceIntegration) return;
    final user = _currentUser();
    if (user?.token?.isNotEmpty != true) return;
    final pending = await _repository.pendingSections(user!.id);
    for (final section in pending) {
      if (_disposed || _pausedForAuth) return;
      await _repository.recordAttempt(section.sectionId);
      final json = section.activityJson;
      var activity = json == null
          ? <Map<String, Object?>>[]
          : (jsonDecode(json) as List)
                .map((item) => Map<String, Object?>.from(item as Map))
                .toList();
      final titles = await collectWindowTitles?.call() ?? false;
      if (!titles) {
        final merged = <(String, String?), int>{};
        for (final item in activity) {
          final key = (item['appName'] as String, item['appId'] as String?);
          merged[key] = (merged[key] ?? 0) + (item['durationSec'] as int);
        }
        activity =
            [
              for (final item in merged.entries)
                {
                  'appName': item.key.$1,
                  'appId': item.key.$2,
                  'windowTitle': null,
                  'durationSec': item.value,
                },
            ]..sort(
              (a, b) =>
                  (b['durationSec'] as int).compareTo(a['durationSec'] as int),
            );
      }
      Future<http.Response> send(List<Map<String, Object?>> items) {
        final total = items.fold<int>(
          0,
          (sum, item) => sum + (item['durationSec'] as int),
        );
        // ignore: avoid_print
        print(
          '[witrack.activity] section=${section.sectionId} '
          'entries=${items.length} totalSec=$total titles=${titles ? 'on' : 'off'}',
        );
        return _api
            .syncAttendance(
              user: user,
              sessionId: section.sectionId,
              startedAt: section.startedAt,
              endedAt: section.lastTo,
              idleMs: section.idleMs,
              pausedMs: section.pausedMs,
              projectId: section.projectId,
              note: section.note,
              activity: items,
            )
            .timeout(const Duration(seconds: 10));
      }

      late http.Response response;
      try {
        response = await send(activity);
        final status = response.statusCode;
        if (activity.isNotEmpty &&
            status >= 400 &&
            status < 500 &&
            status != 401 &&
            status != 429) {
          // ignore: avoid_print
          print(
            '[witrack.outbox] retry_without_activity id=${section.sectionId}',
          );
          response = await send(const []);
        }
      } on TimeoutException {
        await _retry(section.sectionId, 'timeout');
        return;
      } on SocketException {
        await _retry(section.sectionId, 'network_error');
        return;
      } on http.ClientException {
        await _retry(section.sectionId, 'network_error');
        return;
      } on Exception catch (error) {
        await _retry(section.sectionId, error.runtimeType.toString());
        return;
      }

      final status = response.statusCode;
      if (status >= 200 && status < 300) {
        await _repository.markSynced(
          section.sectionId,
          section.lastTo,
          idleMs: section.idleMs,
          pausedMs: section.pausedMs,
          activityJson: Value(section.activityJson),
        );
        _failures = 0;
        _log(
          'synced id=${section.sectionId} to=${section.lastTo.toUtc().toIso8601String()} '
          'idleMs=${section.idleMs} pausedMs=${section.pausedMs}',
        );
        continue;
      }
      if (status == 401) {
        _pausedForAuth = true;
        await _repository.recordFailure(section.sectionId, 'http_401');
        _log('paused reason=http_401 id=${section.sectionId}');
        return;
      }
      if (status == 429 || status >= 500) {
        await _retry(section.sectionId, 'http_$status');
        return;
      }
      if (status >= 400 && status < 500) {
        final body = activity.isNotEmpty
            ? '[response omitted]'
            : _redact(response.body, user.token);
        await _repository.markRejected(section.sectionId, 'http_$status $body');
        _log('rejected id=${section.sectionId} status=$status response=$body');
        continue;
      }
      await _retry(section.sectionId, 'http_$status');
      return;
    }
  }

  Future<void> _retry(String sectionId, String reason) async {
    await _repository.recordFailure(sectionId, reason);
    _failures++;
    final exponent = (_failures - 1).clamp(0, 4).toInt();
    final seconds = (30 * (1 << exponent)).clamp(30, 300).toInt();
    _log('retry id=$sectionId reason=$reason in=${seconds}s');
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: seconds), () {
      _retryTimer = null;
      unawaited(syncPending(force: true));
    });
  }

  String _redact(String value, String? token) {
    var safe = value;
    if (token?.isNotEmpty == true) safe = safe.replaceAll(token!, '[redacted]');
    safe = safe.replaceAll(
      RegExp(r'Bearer\s+[^\s,;"]+', caseSensitive: false),
      'Bearer [redacted]',
    );
    safe = safe.replaceAll(
      RegExp(
        r'''["']?(?:token|authorization|password|secret)["']?\s*:\s*["'][^"']*["']''',
        caseSensitive: false,
      ),
      '"credential":"[redacted]"',
    );
    return safe.length > 512 ? '${safe.substring(0, 512)}…' : safe;
  }

  void _log(String message) {
    // ignore: avoid_print
    print('[witrack.attendance] $message');
  }
}
