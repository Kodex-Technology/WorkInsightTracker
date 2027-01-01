import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/providers.dart';
import 'package:witrack/data/app_update/app_update_service.dart';
import 'package:witrack/data/screenshots/screenshot_store.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';
import 'package:witrack/data/tracking/screenshot_pipeline_log.dart';
import 'package:witrack/data/settings/settings_repository.dart';
import 'package:witrack/domain/tracking/session_clock.dart';
import 'package:witrack/domain/tracking/tracking_section.dart';
import 'package:witrack/domain/tracking/section_activity.dart';
import 'package:witrack/domain/tracking/screenshot_delay.dart';
import 'package:witrack/domain/tracking/tracking_state.dart';
import 'package:witrack/core/config/feature_catalog.dart';
import 'package:witrack/core/config/feature_toggles.dart';
import 'package:witrack/features/auth/auth_controller.dart';
import 'package:witrack/features/tracking/desktop_notices.dart';
import 'package:witrack/platform/tracking_engine.dart';

class TrackingUiState {
  const TrackingUiState({
    this.status = TrackingStatus.stopped,
    this.sessionId,
    this.workspaceId,
    this.projectId,
    this.projectName,
    this.taskId,
    this.taskName,
    this.active = Duration.zero,
    this.idle = Duration.zero,
    this.paused = Duration.zero,
    this.segmentBaselineActive = Duration.zero,
    this.segmentBaselineIdle = Duration.zero,
    this.segmentBaselinePaused = Duration.zero,
    this.currentApp,
    this.secondsSinceLastInput,
    this.isActiveSignal,
    this.activityPercent,
    this.lastScreenshotAt,
    this.nextScreenshotAt,
    this.screenshotEnabled = true,
    this.todayTracked = Duration.zero,
    this.errorMessage,
  });

  final TrackingStatus status;
  final String? sessionId;
  final String? workspaceId;
  final String? projectId;
  final String? projectName;
  final String? taskId;
  final String? taskName;
  final Duration active;
  final Duration idle;
  final Duration paused;
  final Duration segmentBaselineActive;
  final Duration segmentBaselineIdle;
  final Duration segmentBaselinePaused;
  Duration get segmentActive => active - segmentBaselineActive;
  Duration get segmentIdle => idle - segmentBaselineIdle;
  Duration get segmentPaused => paused - segmentBaselinePaused;
  Duration get segmentElapsed => segmentActive + segmentIdle + segmentPaused;
  final String? currentApp;
  final int? secondsSinceLastInput;
  final bool? isActiveSignal;
  final double? activityPercent;
  final DateTime? lastScreenshotAt;
  final DateTime? nextScreenshotAt;
  final bool screenshotEnabled;
  final Duration todayTracked;
  final String? errorMessage;

  Duration get elapsed => active + idle + paused;

  TrackingUiState copyWith({
    TrackingStatus? status,
    String? sessionId,
    String? workspaceId,
    String? projectId,
    String? projectName,
    String? taskId,
    String? taskName,
    Duration? active,
    Duration? idle,
    Duration? paused,
    Duration? segmentBaselineActive,
    Duration? segmentBaselineIdle,
    Duration? segmentBaselinePaused,
    String? currentApp,
    int? secondsSinceLastInput,
    bool? isActiveSignal,
    double? activityPercent,
    DateTime? lastScreenshotAt,
    DateTime? nextScreenshotAt,
    bool? screenshotEnabled,
    Duration? todayTracked,
    String? errorMessage,
    bool clearSession = false,
    bool clearError = false,
    bool clearTask = false,
    bool clearProject = false,
    bool clearNextScreenshot = false,
  }) {
    return TrackingUiState(
      status: status ?? this.status,
      sessionId: clearSession ? null : (sessionId ?? this.sessionId),
      workspaceId: workspaceId ?? this.workspaceId,
      projectId: clearProject ? null : (projectId ?? this.projectId),
      projectName: clearProject ? null : (projectName ?? this.projectName),
      taskId: clearTask || clearProject ? null : (taskId ?? this.taskId),
      taskName: clearTask || clearProject ? null : (taskName ?? this.taskName),
      active: active ?? this.active,
      idle: idle ?? this.idle,
      paused: paused ?? this.paused,
      segmentBaselineActive:
          segmentBaselineActive ?? this.segmentBaselineActive,
      segmentBaselineIdle: segmentBaselineIdle ?? this.segmentBaselineIdle,
      segmentBaselinePaused:
          segmentBaselinePaused ?? this.segmentBaselinePaused,
      currentApp: currentApp ?? this.currentApp,
      secondsSinceLastInput:
          secondsSinceLastInput ?? this.secondsSinceLastInput,
      isActiveSignal: isActiveSignal ?? this.isActiveSignal,
      activityPercent: activityPercent ?? this.activityPercent,
      lastScreenshotAt: lastScreenshotAt ?? this.lastScreenshotAt,
      screenshotEnabled: screenshotEnabled ?? this.screenshotEnabled,
      nextScreenshotAt: clearNextScreenshot
          ? null
          : (nextScreenshotAt ?? this.nextScreenshotAt),
      todayTracked: todayTracked ?? this.todayTracked,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class TrackingController extends Notifier<TrackingUiState> {
  TrackingController({DateTime Function()? now, Random? random})
    : _now = now ?? DateTime.now,
      _random = random ?? Random.secure();

  final DateTime Function() _now;
  final Random _random;
  final SessionClock _clock = SessionClock();
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _uiTicker;
  Timer? _consoleSummaryTimer;
  Timer? _policyRefreshTimer;
  Future<void>? _policyRequest;
  DateTime? _nextPolicyRefresh;
  String? _rejectedPolicyToken;
  int _policyFailures = 0;
  bool _disposed = false;
  Timer? _uploadRetryTimer;
  bool _intervalBusy = false;
  bool _uploadProcessBusy = false;
  bool _uploadsPausedForAuth = false;
  bool _uploadUnauthorizedLogged = false;
  bool _signedOutAfterUnauthorized = false;
  bool _startupScreenshotLogWritten = false;
  String? _pausedUploaderToken;
  DateTime? _authPauseUntil;
  final Set<String> _activeUploadIds = {};
  final Map<String, int> _uploadRetryCounts = {};
  final Map<String, DateTime> _uploadRetryAt = {};
  DateTime? _pendingIntervalAt;
  String? _sessionId;
  String? _currentApp;
  String? _currentExe;
  String? _currentWindowTitle;
  Future<void>? _trackingWrites;
  Map<String, int> _segmentBaseline = const {
    'activeMs': 0,
    'idleMs': 0,
    'pausedMs': 0,
  };
  TrackingSection? _section;
  SectionGap? _gap;
  DateTime? _lastSectionEndedAt;
  TrackingStatus? _captureSkipStatus;
  DateTime? _productivityWindowStart;
  int _activeBuckets = 0;
  int _idleBuckets = 0;
  int _totalBuckets = 0;
  TrackingSettings _settings = const TrackingSettings();

  TrackingEngine get _engine => ref.read(trackingEngineProvider);

  @override
  TrackingUiState build() {
    ref.onDispose(_disposeInternal);
    ref.listen(authControllerProvider, (previous, next) {
      final token = next.user?.token;
      if (previous?.user?.token != token) {
        // ignore: avoid_print
        print(
          '[witrack.screenshots] auth token changed tokenPresent=${token?.isNotEmpty == true ? 'yes' : 'no'} section=${_section?.id ?? 'none'}',
        );
      }
      if (token?.isNotEmpty != true) {
        if (previous?.user != null && _sessionId != null) {
          scheduleMicrotask(() {
            if (!_disposed) unawaited(stop(force: true, reason: 'logout'));
          });
        }
        _policyRefreshTimer?.cancel();
        _nextPolicyRefresh = null;
        _rejectedPolicyToken = null;
        if (_uploadsPausedForAuth) _signedOutAfterUnauthorized = true;
        return;
      }
      if (previous?.user?.token == token &&
          previous?.user?.id == next.user?.id) {
        return;
      }
      _rejectedPolicyToken = null;
      _policyFailures = 0;
      _nextPolicyRefresh = null;
      scheduleMicrotask(() {
        if (_disposed) return;
        unawaited(
          ref
              .read(attendanceOutboxWorkerProvider)
              .syncPending(afterLogin: true),
        );
        unawaited(reloadSettings());
        if (!_uploadsPausedForAuth ||
            token != _pausedUploaderToken ||
            _signedOutAfterUnauthorized) {
          final wasPaused = _uploadsPausedForAuth;
          _uploadsPausedForAuth = false;
          _authPauseUntil = null;
          _uploadUnauthorizedLogged = false;
          _signedOutAfterUnauthorized = false;
          _pausedUploaderToken = null;
          if (wasPaused) {
            // ignore: avoid_print
            print(
              '[witrack.screenshots] uploads resumed reason=sign_in_or_token_change tokenPresent=yes section=${_section?.id ?? 'none'}',
            );
          }
          unawaited(_processPendingUploads(force: true));
        }
      });
    });
    ref.listen<AppUpdateState>(appUpdateControllerProvider, (_, next) {
      if (next.shouldBlock && _sessionId != null) {
        scheduleMicrotask(() {
          if (!_disposed) {
            unawaited(stop(force: true, reason: 'update-required'));
          }
        });
      }
    });
    _uploadRetryTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(_processPendingUploads()),
    );
    _subs.addAll([
      _engine.statusEvents.listen(_onStatus),
      _engine.activitySamples.listen(_onSample),
      _engine.foregroundApps.listen(_onApp),
    ]);
    Future.microtask(_bootstrap);
    return const TrackingUiState();
  }

  Future<void> _bootstrap() async {
    final user = ref.read(authControllerProvider).user;
    if (!_startupScreenshotLogWritten) {
      _startupScreenshotLogWritten = true;
      ScreenshotPipelineLog.startup(
        apiBaseUrl: AppEnv.apiBaseUrl,
        signingBaseUrl: AppEnv.s3SigningApiBaseUrl,
        appEnvironment: AppEnv.current.name,
        tokenPresent: user?.token?.isNotEmpty == true,
      );
    }
    await reloadSettings();
    if (_disposed) return;
    unawaited(ref.read(attendanceOutboxWorkerProvider).syncPending());
    unawaited(_processPendingUploads());
    if (user != null) {
      await ref
          .read(sessionRepositoryProvider)
          .repairCumulativeSessionDurations();
      if (_disposed) return;
      final today = await ref
          .read(sessionRepositoryProvider)
          .trackedToday(user.id);
      final workspaceId = await ref
          .read(projectRepositoryProvider)
          .ensureDefaultWorkspace(user.id);
      state = state.copyWith(todayTracked: today, workspaceId: workspaceId);
    }
  }

  void setWorkspaceId(String workspaceId) {
    state = state.copyWith(workspaceId: workspaceId);
  }

  /// Select project without a task — Start stays disabled until a task is chosen.
  void selectProjectOnly({
    required String projectId,
    required String projectName,
  }) {
    state = state.copyWith(
      projectId: projectId,
      projectName: projectName,
      clearTask: true,
      clearError: true,
    );
  }

  Future<void> selectProject({
    required String projectId,
    required String projectName,
  }) async {
    final task = await ref
        .read(projectRepositoryProvider)
        .firstOpenTask(projectId);
    if (task == null) {
      selectProjectOnly(projectId: projectId, projectName: projectName);
      return;
    }
    await focusWork(
      projectId: projectId,
      projectName: projectName,
      taskId: task.id,
      taskName: task.name,
      startIfStopped: false,
    );
  }

  Future<void> selectTask({
    required String taskId,
    required String taskName,
  }) async {
    final projectId = state.projectId;
    final projectName = state.projectName;
    if (projectId == null || projectName == null) {
      state = state.copyWith(taskId: taskId, taskName: taskName);
      return;
    }
    await focusWork(
      projectId: projectId,
      projectName: projectName,
      taskId: taskId,
      taskName: taskName,
      startIfStopped: false,
    );
  }

  /// Tracking always requires project + task — never project-only.
  Future<void> focusWork({
    required String projectId,
    required String projectName,
    required String taskId,
    required String taskName,
    bool startIfStopped = true,
  }) async {
    final same = state.projectId == projectId && state.taskId == taskId;
    final open =
        state.status == TrackingStatus.tracking ||
        state.status == TrackingStatus.idle ||
        state.status == TrackingStatus.paused;

    if (open) {
      if (same) return;
      await _resegment(
        projectId: projectId,
        projectName: projectName,
        taskId: taskId,
        taskName: taskName,
        resumeStatus: state.status,
      );
      return;
    }

    state = state.copyWith(
      projectId: projectId,
      projectName: projectName,
      taskId: taskId,
      taskName: taskName,
      clearError: true,
    );
    if (startIfStopped) {
      await start();
    }
  }

  bool get _isOpen =>
      state.status == TrackingStatus.tracking ||
      state.status == TrackingStatus.idle ||
      state.status == TrackingStatus.paused;

  /// Office rule: finalize the open segment before complete/delete.
  Future<void> stopBeforeMutate() async {
    if (_isOpen) await stop();
  }

  /// After delete/complete — keep selection on another open task, never auto-start.
  Future<void> retargetAfterTaskGone(String taskId) async {
    if (state.taskId != taskId) return;
    final projectId = state.projectId;
    final projectName = state.projectName;
    if (projectId == null || projectName == null) {
      state = state.copyWith(clearTask: true);
      return;
    }
    final open = await ref
        .read(projectRepositoryProvider)
        .listOpenTasks(projectId);
    if (open.isEmpty) {
      state = state.copyWith(clearTask: true);
      return;
    }
    final next = open.first;
    await focusWork(
      projectId: projectId,
      projectName: projectName,
      taskId: next.id,
      taskName: next.name,
      startIfStopped: false,
    );
  }

  /// After project archive — select another project+task, never auto-start.
  Future<void> retargetAfterProjectGone(String projectId) async {
    if (state.projectId != projectId) return;
    final workspaceId = state.workspaceId;
    if (workspaceId == null) {
      state = state.copyWith(clearProject: true);
      return;
    }
    final projects = await ref
        .read(projectRepositoryProvider)
        .watchActiveProjects(workspaceId)
        .first;
    if (projects.isEmpty) {
      state = state.copyWith(clearProject: true);
      return;
    }
    final next = projects.first;
    final task = await ref
        .read(projectRepositoryProvider)
        .firstOpenTask(next.id);
    if (task == null) {
      selectProjectOnly(projectId: next.id, projectName: next.name);
      return;
    }
    await focusWork(
      projectId: next.id,
      projectName: next.name,
      taskId: task.id,
      taskName: task.name,
      startIfStopped: false,
    );
  }

  Future<void> _resegment({
    required String projectId,
    required String projectName,
    required String taskId,
    required String taskName,
    required TrackingStatus resumeStatus,
  }) async {
    final user = ref.read(authControllerProvider).user;
    if (user == null) return;
    final previous = _sessionId;
    final now = _now();
    if (previous != null) {
      _clock.tick(now);
      await ref
          .read(sessionRepositoryProvider)
          .closeOpenAppUsage(sessionId: previous, at: now);
      await ref
          .read(sessionRepositoryProvider)
          .closeOpenIdleInterval(sessionId: previous, at: now);
      final snap = _segmentDurations();
      await ref
          .read(sessionRepositoryProvider)
          .completeSession(
            sessionId: previous,
            activeMs: snap['activeMs']!,
            idleMs: snap['idleMs']!,
            pausedMs: snap['pausedMs']!,
          );
    }

    final workspaceId =
        state.workspaceId ??
        await ref
            .read(projectRepositoryProvider)
            .ensureDefaultWorkspace(user.id);
    final sessionId = await ref
        .read(sessionRepositoryProvider)
        .createSession(
          userId: user.id,
          workspaceId: workspaceId,
          projectId: projectId,
          taskId: taskId,
          startedAt: now,
        );
    _sessionId = sessionId;
    _activeBuckets = 0;
    _idleBuckets = 0;
    _totalBuckets = 0;
    _productivityWindowStart = now.toUtc();
    _clock.start(now);
    _segmentBaseline = _clock.snapshotMs();
    final nextStatus =
        resumeStatus == TrackingStatus.paused ||
            resumeStatus == TrackingStatus.idle
        ? resumeStatus
        : TrackingStatus.tracking;
    if (nextStatus != TrackingStatus.tracking) {
      _clock.transition(nextStatus, now);
    }
    final today = await ref
        .read(sessionRepositoryProvider)
        .trackedToday(user.id);
    state = state.copyWith(
      status: nextStatus,
      sessionId: sessionId,
      workspaceId: workspaceId,
      projectId: projectId,
      projectName: projectName,
      taskId: taskId,
      taskName: taskName,
      segmentBaselineActive: Duration.zero,
      segmentBaselineIdle: Duration.zero,
      segmentBaselinePaused: Duration.zero,
      active: _clock.active,
      idle: _clock.idle,
      paused: _clock.paused,
      todayTracked: today,
      clearError: true,
    );
    if (nextStatus == TrackingStatus.tracking) {
      _rescheduleScreenshots();
    }
  }

  Future<void> reloadSettings() async {
    final pending = _policyRequest;
    if (pending != null) {
      await pending;
      if (!_disposed &&
          _rejectedPolicyToken !=
              ref.read(authControllerProvider).user?.token &&
          _policyRequestToken != ref.read(authControllerProvider).user?.token) {
        await reloadSettings();
      }
      return;
    }
    final request = _loadTrackingSettings();
    _policyRequest = request;
    try {
      await request;
    } finally {
      _policyRequest = null;
    }
  }

  String? _policyRequestToken;

  Future<void> _loadTrackingSettings() async {
    final repository = ref.read(settingsRepositoryProvider);
    final token = ref.read(authControllerProvider).user?.token;
    _policyRequestToken = token;
    _policyRefreshTimer?.cancel();
    var next = await repository.load();
    var source = await repository.hasCachedPolicy() ? 'cache' : 'defaults';
    if (token?.isNotEmpty == true &&
        token != _rejectedPolicyToken &&
        !(_policyFailures > 0 &&
            _nextPolicyRefresh?.isAfter(DateTime.now()) == true)) {
      try {
        final remote = await repository.loadRemote(token: token!);
        if (_disposed ||
            ref.read(authControllerProvider).user?.token != token) {
          return;
        }
        if (remote == null) {
          throw const FormatException('No organization policy');
        }
        next = await repository.cacheRemote(remote);
        source = 'server';
        _policyFailures = 0;
      } catch (error) {
        if (_disposed ||
            ref.read(authControllerProvider).user?.token != token) {
          return;
        }
        _policyFailures = (_policyFailures + 1).clamp(1, 4);
        if (repository.lastRemoteStatus == 401) _rejectedPolicyToken = token;
        // ignore: avoid_print
        print(
          '[witrack.settings] fetch failed type=${error.runtimeType} '
          'status=${repository.lastRemoteStatus ?? 'network'} source=$source',
        );
      }
    }
    if (_disposed || ref.read(authControllerProvider).user?.token != token) {
      return;
    }
    final changed =
        next.screenshotEnabled != _settings.screenshotEnabled ||
        next.screenshotIntervalMinutes != _settings.screenshotIntervalMinutes ||
        next.idleThresholdMinutes != _settings.idleThresholdMinutes ||
        next.autoPauseOnIdle != _settings.autoPauseOnIdle ||
        next.excludeIdleFromActive != _settings.excludeIdleFromActive ||
        next.collectWindowTitles != _settings.collectWindowTitles ||
        next.notifyOnScreenshot != _settings.notifyOnScreenshot;
    final scheduleChanged =
        next.screenshotEnabled != _settings.screenshotEnabled ||
        next.screenshotIntervalMinutes != _settings.screenshotIntervalMinutes;
    _clock.tick(_now());
    _clock.excludeIdleFromActive = next.excludeIdleFromActive;
    final titlesDisabled =
        _settings.collectWindowTitles && !next.collectWindowTitles;
    _settings = next;
    if (titlesDisabled) {
      _currentWindowTitle = null;
      if (_sessionId != null && _section != null) {
        final at = _now();
        final app = _currentApp ?? 'Unknown';
        final exe = _currentExe;
        unawaited(
          _queueTrackingWrite(() async {
            final sessionId = _sessionId;
            if (sessionId == null) return;
            await ref
                .read(sessionRepositoryProvider)
                .openAppUsage(
                  sessionId: sessionId,
                  appName: app,
                  exeName: exe,
                  at: at,
                );
          }),
        );
      }
    }
    state = state.copyWith(screenshotEnabled: next.screenshotEnabled);
    if (_sessionId != null) {
      state = state.copyWith(
        active: _clock.active,
        idle: _clock.idle,
        paused: _clock.paused,
        activityPercent: _liveProductivity,
      );
    }
    try {
      await _engine.updatePolicies(
        idleThresholdSeconds: next.idleThresholdMinutes * 60,
        autoPauseOnIdle: next.autoPauseOnIdle,
        collectWindowTitles: next.collectWindowTitles,
      );
    } catch (error) {
      // ignore: avoid_print
      print(
        '[witrack.settings] native policy update failed type=${error.runtimeType}',
      );
    }
    if (_disposed) return;
    if (scheduleChanged) _rescheduleScreenshots();
    if (token?.isNotEmpty == true && token != _rejectedPolicyToken) {
      final delay = Duration(minutes: 1 << (_policyFailures - 1).clamp(0, 3));
      _nextPolicyRefresh = DateTime.now().add(delay);
      _policyRefreshTimer = Timer(delay, () {
        _nextPolicyRefresh = null;
        unawaited(reloadSettings());
      });
    } else {
      _nextPolicyRefresh = null;
    }
    // ignore: avoid_print
    print(
      '[witrack.settings] source=$source changed=$changed '
      'interval=${next.screenshotIntervalMinutes} enabled=${next.screenshotEnabled} '
      'idle=${next.idleThresholdMinutes} autoPause=${next.autoPauseOnIdle} '
      'excludeIdle=${next.excludeIdleFromActive} titles=${next.collectWindowTitles} '
      'notify=${next.notifyOnScreenshot} '
      'nextRefresh=${_nextPolicyRefresh?.toIso8601String() ?? 'sign_in_required'}',
    );
  }

  bool get _canCapture =>
      !_disposed && state.status == TrackingStatus.tracking && _section != null;

  void _sectionLog(String message) {
    // ignore: avoid_print
    print('[witrack.sections] $message');
  }

  void _logCaptureSkipped() {
    final status = state.status;
    if (status != TrackingStatus.idle && status != TrackingStatus.paused) {
      return;
    }
    if (_captureSkipStatus == status) return;
    _captureSkipStatus = status;
    _sectionLog('capture skipped status=${status.name} section=none');
  }

  void _openSection(String reason, DateTime at) {
    if (_section != null) return;
    // The gap that follows the previous section ends exactly where this one
    // opens, so sections stay contiguous.
    _endGap(reason, at);
    final lastEnd = _lastSectionEndedAt;
    if (lastEnd != null && at.isBefore(lastEnd)) at = lastEnd;
    _clock.tick(at);
    final section = TrackingSection(
      startedAt: at,
      idleBaselineMs: _clock.idle.inMilliseconds,
      pausedBaselineMs: _clock.paused.inMilliseconds,
      userId: ref.read(authControllerProvider).user?.id,
      projectId: state.projectId,
      note: state.taskName ?? state.projectName,
    );
    _section = section;
    if (_sessionId != null) {
      final app = _currentApp ?? 'Unknown';
      final exe = _currentExe;
      final title = _settings.collectWindowTitles ? _currentWindowTitle : null;
      unawaited(
        _queueTrackingWrite(() async {
          final sessionId = _sessionId;
          if (sessionId == null) return;
          await ref
              .read(sessionRepositoryProvider)
              .openAppUsage(
                sessionId: sessionId,
                appName: app,
                exeName: exe,
                windowTitle: title,
                at: at,
              );
        }),
      );
    }
    _captureSkipStatus = null;
    final utc = at.toUtc();
    final karachi = utc
        .add(const Duration(hours: 5))
        .toIso8601String()
        .replaceFirst('Z', '+05:00');
    _sectionLog(
      'opened id=${section.id} reason=$reason '
      'from=${utc.toIso8601String()} fromKarachi=$karachi',
    );
    // Extended section first so the outbox never sees the new one ahead of it.
    unawaited(_writeAttendanceSection(section, at));
  }

  Future<void>? _closeSection(
    String reason,
    DateTime at, {
    int? secondsSinceLastInput,
  }) {
    final section = _section;
    if (section == null) {
      // Stop / logout / exit while still idle or paused ends the gap here.
      if (reason == 'idle' || reason == 'pause') return null;
      return _endGap(reason, at);
    }
    _section = null;
    _consoleSummaryTimer?.cancel();
    _clock.tick(at);
    final end = section.endAt(
      at,
      secondsSinceLastInput: reason == 'idle' ? secondsSinceLastInput : null,
    );
    var activeEnd = reason == 'idle' && secondsSinceLastInput != null
        ? at.subtract(Duration(seconds: secondsSinceLastInput))
        : at;
    if (activeEnd.isBefore(section.startedAt)) activeEnd = section.startedAt;
    if (activeEnd.isAfter(end)) activeEnd = end;
    _lastSectionEndedAt = end;
    final durationSeconds =
        end.millisecondsSinceEpoch ~/ 1000 -
        section.startedAt.millisecondsSinceEpoch ~/ 1000;
    _sectionLog(
      'closed id=${section.id} reason=$reason '
      'from=${section.startedAt.toUtc().toIso8601String()} '
      'to=${end.toUtc().toIso8601String()} durationSeconds=$durationSeconds '
      'screenshotCount=${section.screenshotCount}'
      '${reason == 'idle' ? ' endSource=${secondsSinceLastInput == null ? 'eventTime' : 'lastInput'}' : ''}',
    );
    final inSection = _inSectionTotals(section);
    if (reason == 'idle' || reason == 'pause') {
      // The idle / paused time after this section belongs to it: keep the
      // section's end where it is and extend it when the gap ends.
      final type = reason == 'idle' ? GapType.idle : GapType.paused;
      _gap = SectionGap(
        section: section,
        type: type,
        startedAt: end,
        inSectionIdleMs: inSection.idleMs,
        inSectionPausedMs: inSection.pausedMs,
        heartbeatAt: at,
      );
      _sectionLog(
        'gap started type=${type.name} id=${section.id} '
        'start=${end.toUtc().toIso8601String()}',
      );
    } else {
      _logFinalPayload(section, end, inSection.idleMs, inSection.pausedMs);
    }
    if (_sessionId != null) {
      unawaited(
        _queueTrackingWrite(() async {
          final sessionId = _sessionId;
          if (sessionId != null) {
            await ref
                .read(sessionRepositoryProvider)
                .closeOpenAppUsage(sessionId: sessionId, at: activeEnd);
          }
        }),
      );
    }
    return _writeAttendanceSection(
      section,
      end,
      closed: true,
      activityEnd: activeEnd,
    );
  }

  Future<void>? _endGap(String reason, DateTime at) {
    final gap = _gap;
    if (gap == null) return null;
    _gap = null;
    final section = gap.section;
    final end = gap.endAt(at);
    final totals = gap.totals(end);
    _lastSectionEndedAt = end;
    _sectionLog(
      'gap ended type=${gap.type.name} id=${section.id} reason=$reason '
      'end=${end.toUtc().toIso8601String()} '
      'idleMs=${totals.idleMs} pausedMs=${totals.pausedMs}',
    );
    _logFinalPayload(section, end, totals.idleMs, totals.pausedMs);
    final userId = section.userId;
    if (userId == null) return Future<void>.value();
    return _saveAttendanceSection(
      section: section,
      to: end,
      userId: userId,
      idleMs: totals.idleMs,
      pausedMs: totals.pausedMs,
      closed: true,
    );
  }

  /// Keeps the outbox row of the section the open gap belongs to current.
  void _heartbeatGap(DateTime now) {
    final gap = _gap;
    final userId = gap?.section.userId;
    if (gap == null || userId == null) return;
    if (now.difference(gap.lastHeartbeatAt) < const Duration(minutes: 1)) {
      return;
    }
    gap.lastHeartbeatAt = now;
    final to = gap.endAt(now);
    final totals = gap.totals(to);
    _sectionLog(
      'gap heartbeat type=${gap.type.name} id=${gap.section.id} '
      'to=${to.toUtc().toIso8601String()} '
      'idleMs=${totals.idleMs} pausedMs=${totals.pausedMs}',
    );
    unawaited(
      _saveAttendanceSection(
        section: gap.section,
        to: to,
        userId: userId,
        idleMs: totals.idleMs,
        pausedMs: totals.pausedMs,
        closed: true,
      ),
    );
  }

  void _logFinalPayload(
    TrackingSection section,
    DateTime to,
    int idleMs,
    int pausedMs,
  ) {
    _sectionLog(
      'final payload id=${section.id} '
      'from=${section.startedAt.toUtc().toIso8601String()} '
      'to=${to.toUtc().toIso8601String()} idleMs=$idleMs pausedMs=$pausedMs',
    );
  }

  ({int idleMs, int pausedMs}) _inSectionTotals(TrackingSection section) => (
    idleMs: (_clock.idle.inMilliseconds - section.idleBaselineMs)
        .clamp(0, 1 << 62)
        .toInt(),
    pausedMs: (_clock.paused.inMilliseconds - section.pausedBaselineMs)
        .clamp(0, 1 << 62)
        .toInt(),
  );

  Future<void> _writeAttendanceSection(
    TrackingSection section,
    DateTime to, {
    bool closed = false,
    DateTime? activityEnd,
  }) {
    final userId = section.userId;
    if (userId == null) return Future<void>.value();
    final totals = _inSectionTotals(section);
    final idleMs = totals.idleMs;
    final pausedMs = totals.pausedMs;
    final collectTitles = _settings.collectWindowTitles;
    final windowEnd = activityEnd ?? to;
    return _queueTrackingWrite(() async {
      final intervals = await ref
          .read(sessionRepositoryProvider)
          .appUsageForUserWindow(
            userId: userId,
            start: section.startedAt,
            end: windowEnd,
          );
      final activity = sectionActivity(
        intervals: intervals,
        start: section.startedAt,
        activeEnd: windowEnd,
        idleMs: idleMs,
        pausedMs: pausedMs,
        collectWindowTitles: collectTitles,
        onExcess: () => _sectionLog(
          'warning activity exceeds active time id=${section.id}',
        ),
      );
      await _saveAttendanceSectionNow(
        section: section,
        to: to,
        userId: userId,
        idleMs: idleMs,
        pausedMs: pausedMs,
        closed: closed,
        activityJson: jsonEncode(activity),
      );
    });
  }

  Future<void> _saveAttendanceSection({
    required TrackingSection section,
    required DateTime to,
    required String userId,
    required int idleMs,
    required int pausedMs,
    required bool closed,
    String? activityJson,
  }) => _queueTrackingWrite(
    () => _saveAttendanceSectionNow(
      section: section,
      to: to,
      userId: userId,
      idleMs: idleMs,
      pausedMs: pausedMs,
      closed: closed,
      activityJson: activityJson,
    ),
  );

  Future<void> _saveAttendanceSectionNow({
    required TrackingSection section,
    required DateTime to,
    required String userId,
    required int idleMs,
    required int pausedMs,
    required bool closed,
    String? activityJson,
  }) async {
    try {
      await ref
          .read(attendanceOutboxRepositoryProvider)
          .saveSection(
            sectionId: section.id,
            userId: userId,
            startedAt: section.startedAt,
            lastTo: to,
            idleMs: idleMs,
            pausedMs: pausedMs,
            projectId: section.projectId,
            note: section.note,
            closed: closed,
            activityJson: activityJson,
          );
      unawaited(ref.read(attendanceOutboxWorkerProvider).syncPending());
    } catch (error) {
      _sectionLog(
        'local attendance write failed id=${section.id} '
        'errorType=${error.runtimeType}',
      );
      if (!_disposed) {
        state = state.copyWith(
          errorMessage: 'Attendance section could not be saved locally.',
        );
      }
    }
  }

  Future<void> _queueTrackingWrite(Future<void> Function() write) {
    final previous = _trackingWrites;
    final operation = previous == null
        ? Future<void>.sync(write)
        : previous.then((_) => write());
    late final Future<void> completed;
    completed = operation
        .catchError((Object error, StackTrace stack) {
          _sectionLog(
            'local tracking write failed errorType=${error.runtimeType}',
          );
          if (!_disposed) {
            state = state.copyWith(
              errorMessage: 'Tracking data could not be saved locally.',
            );
          }
        })
        .whenComplete(() {
          if (identical(_trackingWrites, completed)) _trackingWrites = null;
        });
    _trackingWrites = completed;
    return completed;
  }

  Future<void> syncPendingAttendance() async {
    await ref.read(attendanceOutboxWorkerProvider).syncPending(force: true);
  }

  Future<void> start() async {
    await ref.read(attendanceOutboxStartupProvider);
    final user = ref.read(authControllerProvider).user;
    if (user == null) {
      state = state.copyWith(errorMessage: 'Sign in required.');
      return;
    }
    if (!state.status.canStart) return;

    state = state.copyWith(
      status: TrackingStatus.initializing,
      clearError: true,
    );
    try {
      await reloadSettings();
      final workspaceId =
          state.workspaceId ??
          await ref
              .read(projectRepositoryProvider)
              .ensureDefaultWorkspace(user.id);
      final sessionStartedAt = _now();
      final sessionId = await ref
          .read(sessionRepositoryProvider)
          .createSession(
            userId: user.id,
            workspaceId: workspaceId,
            projectId: state.projectId,
            taskId: state.taskId,
            startedAt: sessionStartedAt,
          );
      _sessionId = sessionId;
      _activeBuckets = 0;
      _idleBuckets = 0;
      _totalBuckets = 0;
      _productivityWindowStart = _now().toUtc();
      _clock.start(sessionStartedAt);
      _segmentBaseline = _clock.snapshotMs();
      _startTicker();
      await _engine.start();
      _openSection('start', _now());
      state = state.copyWith(
        status: TrackingStatus.tracking,
        sessionId: sessionId,
        workspaceId: workspaceId,
        active: _clock.active,
        idle: _clock.idle,
        paused: _clock.paused,
        segmentBaselineActive: Duration.zero,
        segmentBaselineIdle: Duration.zero,
        segmentBaselinePaused: Duration.zero,
      );
      _rescheduleScreenshots();
    } catch (e) {
      state = state.copyWith(
        status: TrackingStatus.error,
        errorMessage: e.toString(),
        clearSession: true,
      );
      _sessionId = null;
      unawaited(_closeSection('stop', _now()) ?? Future<void>.value());
      _stopTicker();
      _consoleSummaryTimer?.cancel();
    }
  }

  Future<void> pause() async {
    if (!state.status.canPause) return;
    final pausedAt = _now();
    final attendanceWrite = _closeSection('pause', pausedAt);
    _gap?.markPaused(pausedAt);
    if (attendanceWrite != null) await attendanceWrite;
    _consoleSummaryTimer?.cancel();
    state = state.copyWith(clearNextScreenshot: true);
    await _engine.pause();
    _consoleSummaryTimer?.cancel();
    state = state.copyWith(clearNextScreenshot: true);
  }

  Future<void> resume() async {
    if (!state.status.canResume) return;
    await _engine.resume();
    if (_clock.status == TrackingStatus.paused) {
      _clock.transition(TrackingStatus.tracking, _now());
      state = state.copyWith(status: TrackingStatus.tracking);
    }
    _openSection('resume', _now());
    _rescheduleScreenshots();
  }

  /// Force-stop for logout / app close — no UI confirm.
  Future<void> stopForExit({String reason = 'exit'}) async {
    if (state.status == TrackingStatus.stopped && _sessionId == null) return;
    await stop(force: true, reason: reason);
  }

  Future<void> stop({bool force = false, String reason = 'stop'}) async {
    if (!force &&
        !state.status.canStop &&
        state.status != TrackingStatus.error) {
      return;
    }
    final stoppedAt = _now();
    _clock.tick(stoppedAt);
    final attendanceWrite = _closeSection(reason, stoppedAt);
    if (attendanceWrite != null) await attendanceWrite;
    final sessionId = _sessionId;
    _consoleSummaryTimer?.cancel();
    try {
      await _engine.stop();
    } catch (_) {}
    final now = _now();
    _clock.transition(TrackingStatus.stopped, now);
    _stopTicker();
    if (sessionId != null) {
      await ref
          .read(sessionRepositoryProvider)
          .closeOpenAppUsage(sessionId: sessionId, at: now);
      await ref
          .read(sessionRepositoryProvider)
          .closeOpenIdleInterval(sessionId: sessionId, at: now);
      final snap = _segmentDurations();
      await ref
          .read(sessionRepositoryProvider)
          .completeSession(
            sessionId: sessionId,
            activeMs: snap['activeMs']!,
            idleMs: snap['idleMs']!,
            pausedMs: snap['pausedMs']!,
            endedAt: now,
          );
      final user = ref.read(authControllerProvider).user;
      if (user != null) {
        final today = await ref
            .read(sessionRepositoryProvider)
            .trackedToday(user.id);
        state = state.copyWith(todayTracked: today);
      }
    }
    _sessionId = null;
    _productivityWindowStart = null;
    // Stopped UI shows a clean 00:00:00 segment; day totals hold finished time.
    state = TrackingUiState(
      status: TrackingStatus.stopped,
      workspaceId: state.workspaceId,
      projectId: state.projectId,
      projectName: state.projectName,
      taskId: state.taskId,
      taskName: state.taskName,
      active: Duration.zero,
      idle: Duration.zero,
      paused: Duration.zero,
      currentApp: state.currentApp,
      activityPercent: state.activityPercent,
      todayTracked: state.todayTracked,
      lastScreenshotAt: state.lastScreenshotAt,
      screenshotEnabled: _settings.screenshotEnabled,
    );
  }

  Future<void> captureTestScreenshot() async {
    final sessionId = _sessionId;
    if (sessionId == null || !_canCapture) {
      _logCaptureSkipped();
      state = state.copyWith(
        errorMessage: 'Start tracking to capture a test screenshot.',
      );
      return;
    }
    await _captureNow(isTest: true);
  }

  void _rescheduleScreenshots() {
    _consoleSummaryTimer?.cancel();
    state = state.copyWith(clearNextScreenshot: true);
    if (_sessionId != null && _canCapture) {
      final interval = _nextScreenshotDelay();
      if (_settings.screenshotEnabled) {
        state = state.copyWith(nextScreenshotAt: _now().add(interval));
      }
      _consoleSummaryTimer = Timer(interval, _onTrackingInterval);
    }
  }

  Future<void> _onTrackingInterval() async {
    if (_intervalBusy || _sessionId == null || !_canCapture) return;
    _intervalBusy = true;
    try {
      _logTrackingSummary();
      final intervalAt = _now();
      _clock.tick(intervalAt);
      final section = _section;
      if (section != null) {
        section.lastUpdateAt = intervalAt;
        await _writeAttendanceSection(section, intervalAt);
        _sectionLog(
          'updated id=${section.id} to=${intervalAt.toUtc().toIso8601String()}',
        );
      }
      if (_settings.screenshotEnabled) {
        _pendingIntervalAt = intervalAt;
        try {
          await _captureNow(isTest: false);
        } finally {
          _pendingIntervalAt = null;
        }
      }
      if (_sessionId != null && _canCapture) {
        await _startIntervalSegment(_now());
      }
    } finally {
      _intervalBusy = false;
      // Timer.periodic callbacks are not awaited. Schedule the next occurrence
      // after this one finishes so transient API/capture failures don't stop
      // future attendance updates.
      if (_sessionId != null && _canCapture) {
        final interval = _nextScreenshotDelay();
        state = state.copyWith(
          nextScreenshotAt: _settings.screenshotEnabled
              ? _now().add(interval)
              : null,
          clearNextScreenshot: !_settings.screenshotEnabled,
        );
        _consoleSummaryTimer?.cancel();
        _consoleSummaryTimer = Timer(interval, _onTrackingInterval);
      }
    }
  }

  Duration _nextScreenshotDelay() {
    final maxSeconds = _settings.screenshotIntervalMinutes.clamp(1, 240) * 60;
    final minimum = (maxSeconds + 1) ~/ 2;
    final delay = nextScreenshotDelay(maxSeconds, _random);
    // ignore: avoid_print
    print(
      '[witrack.screenshots] next capture in ${delay.inSeconds}s '
      '(range $minimum-$maxSeconds s)',
    );
    return delay;
  }

  Future<void> _startIntervalSegment(DateTime at) {
    final app = _currentApp ?? 'Unknown';
    final exe = _currentExe;
    final title = _settings.collectWindowTitles ? _currentWindowTitle : null;
    final hasSection = _section != null;
    return _queueTrackingWrite(
      () => _startIntervalSegmentNow(at, hasSection, app, exe, title),
    );
  }

  Future<void> _startIntervalSegmentNow(
    DateTime at,
    bool hasSection,
    String app,
    String? exe,
    String? title,
  ) async {
    final user = ref.read(authControllerProvider).user;
    final previous = _sessionId;
    if (user == null || previous == null) return;
    _clock.tick(at);
    final baseline = _clock.snapshotMs();
    final snapshot = _segmentDurations();
    await ref
        .read(sessionRepositoryProvider)
        .closeOpenAppUsage(sessionId: previous, at: at);
    await ref
        .read(sessionRepositoryProvider)
        .closeOpenIdleInterval(sessionId: previous, at: at);
    await ref
        .read(sessionRepositoryProvider)
        .completeSession(
          sessionId: previous,
          activeMs: snapshot['activeMs']!,
          idleMs: snapshot['idleMs']!,
          pausedMs: snapshot['pausedMs']!,
          endedAt: at,
        );
    await ref
        .read(sessionRepositoryProvider)
        .addEvent(sessionId: previous, type: 'interval_completed', at: at);
    final nextId = await ref
        .read(sessionRepositoryProvider)
        .createSession(
          userId: user.id,
          workspaceId: state.workspaceId,
          projectId: state.projectId,
          taskId: state.taskId,
          startedAt: at,
        );
    _sessionId = nextId;
    _segmentBaseline = baseline;
    _activeBuckets = 0;
    _idleBuckets = 0;
    _totalBuckets = 0;
    _productivityWindowStart = at.toUtc();
    if (hasSection) {
      await ref
          .read(sessionRepositoryProvider)
          .openAppUsage(
            sessionId: nextId,
            appName: app,
            exeName: exe,
            windowTitle: title,
            at: at,
          );
    }
    if (state.status == TrackingStatus.idle) {
      await ref
          .read(sessionRepositoryProvider)
          .openIdleInterval(sessionId: nextId, at: at);
    }
    state = state.copyWith(
      sessionId: nextId,
      segmentBaselineActive: Duration(milliseconds: baseline['activeMs']!),
      segmentBaselineIdle: Duration(milliseconds: baseline['idleMs']!),
      segmentBaselinePaused: Duration(milliseconds: baseline['pausedMs']!),
    );
  }

  void _logTrackingSummary() {
    if (_sessionId == null || !state.status.isRunning) return;
    final summary = <String, Object?>{
      'sessionId': _sessionId,
      'at': DateTime.now().toUtc().toIso8601String(),
      'status': state.status.name,
      'intervalMinutes': _settings.screenshotIntervalMinutes,
      'screenshotEnabled': _settings.screenshotEnabled,
      'activeMs': _clock.active.inMilliseconds,
      'idleMs': _clock.idle.inMilliseconds,
      'pausedMs': _clock.paused.inMilliseconds,
      'activityPercent': state.activityPercent,
      'secondsSinceLastInput': state.secondsSinceLastInput,
      'foregroundApp': state.currentApp,
    };
    final line = jsonEncode(summary);
    developer.log('Tracking interval summary: $line', name: 'witrack.tracking');
    // ignore: avoid_print
    print('[witrack.tracking] $line');
  }

  Future<void> _captureNow({required bool isTest}) async {
    final sessionId = _sessionId;
    if (sessionId == null) return;
    if (!_canCapture) {
      _logCaptureSkipped();
      return;
    }
    final section = _section!;
    if (!_settings.screenshotEnabled) return;
    try {
      final images = await _engine.captureDisplays();
      if (!_canCapture || _section != section) {
        _logCaptureSkipped();
        return;
      }
      section.screenshotCount += images.length;
      // ignore: avoid_print
      print(
        '[witrack.screenshots] Capture triggered: session=$sessionId section=${section.id} '
        'test=$isTest displays=${images.length}',
      );
      final store = ref.read(screenshotStoreProvider);
      final windowEnd = (isTest ? _now() : (_pendingIntervalAt ?? _now()))
          .toUtc();
      final windowStart = _productivityWindowStart ?? windowEnd;
      final productivity = await ref
          .read(sessionRepositoryProvider)
          .productivityForWindow(
            sessionId: sessionId,
            windowStart: windowStart,
            windowEnd: windowEnd,
            excludeIdleFromActive: _settings.excludeIdleFromActive,
            idleThresholdSeconds: _settings.idleThresholdMinutes * 60,
          );
      final productivityMeta = productivity.toJson();
      DateTime? last;
      for (final image in images) {
        final Screenshot row;
        try {
          row = await store.persistCapture(
            userId: ref.read(authControllerProvider).user?.id,
            sessionId: sessionId,
            sectionId: section.id,
            projectId: state.projectId,
            taskId: state.taskId,
            displayIndex: image.displayIndex,
            width: image.width,
            height: image.height,
            pngBytes: image.pngBytes,
            takenAt: windowEnd,
            isTestCapture: isTest,
            metadata: {
              'source': isTest ? 'test_capture' : 'interval',
              if (state.projectName != null) 'projectName': state.projectName,
              if (state.taskName != null) 'taskName': state.taskName,
              ...productivityMeta,
            },
          );
        } catch (error, stackTrace) {
          // ignore: avoid_print
          print(
            '[witrack.screenshots] [1/6 detected] display=${image.displayIndex} '
            'bytes=${image.pngBytes.length} session=$sessionId section=${section.id} savedLocally=no '
            'errorType=${error.runtimeType} reason=${ScreenshotPipelineLog.excerpt('$error', secrets: [ref.read(authControllerProvider).user?.token ?? ''])}',
          );
          developer.log(
            'Screenshot local persistence failed: ${ScreenshotPipelineLog.safeText('$error', secrets: [ref.read(authControllerProvider).user?.token ?? ''])}',
            name: 'witrack.screenshots',
            error: ScreenshotPipelineLog.safeText(
              '$error',
              secrets: [ref.read(authControllerProvider).user?.token ?? ''],
            ),
            stackTrace: stackTrace,
          );
          rethrow;
        }
        ScreenshotPipelineLog.step(
          row.id,
          '1/6 detected',
          'captured display=${image.displayIndex} bytes=${image.pngBytes.length} '
              'session=$sessionId section=${section.id} savedLocally=yes',
        );
        final authUser = ref.read(authControllerProvider).user;
        await store.updateUploadStatus(id: row.id, status: 'pending');
        if (authUser != null) {
          _launchScreenshotUpload(row, authUser, image.pngBytes);
        }
        last = row.takenAt;
      }
      // Next interval starts after this capture (shared across multi-display).
      _productivityWindowStart = windowEnd;
      if (last != null) {
        state = state.copyWith(
          lastScreenshotAt: last.toLocal(),
          activityPercent: productivity.percent,
        );
        await ref
            .read(sessionRepositoryProvider)
            .addEvent(
              sessionId: sessionId,
              type: isTest ? 'screenshot_test' : 'screenshot',
              payload:
                  '${images.length} display(s) · ${productivity.percent.toStringAsFixed(0)}% productive',
            );
      }
    } catch (e, stackTrace) {
      // ignore: avoid_print
      print(
        '[witrack.screenshots] capture pipeline failed section=${section.id} '
        'errorType=${e.runtimeType} reason=${ScreenshotPipelineLog.excerpt('$e', secrets: [ref.read(authControllerProvider).user?.token ?? ''])}',
      );
      developer.log(
        'Screenshot capture pipeline failed: ${ScreenshotPipelineLog.safeText('$e', secrets: [ref.read(authControllerProvider).user?.token ?? ''])}',
        name: 'witrack.screenshots',
        error: ScreenshotPipelineLog.safeText(
          '$e',
          secrets: [ref.read(authControllerProvider).user?.token ?? ''],
        ),
        stackTrace: stackTrace,
      );
      state = state.copyWith(
        errorMessage:
            'Screenshot failed: ${ScreenshotPipelineLog.excerpt('$e', secrets: [ref.read(authControllerProvider).user?.token ?? ''])}',
      );
    }
  }

  void _launchScreenshotUpload(
    Screenshot row,
    AuthUser user,
    Uint8List pngBytes,
  ) {
    unawaited(
      _guardUpload(() => _uploadScreenshotRow(row, user, pngBytes: pngBytes)),
    );
  }

  Future<void> _guardUpload(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      // ignore: avoid_print
      print(
        '[witrack.error] background screenshot work failed '
        'errorType=${error.runtimeType} retry=pending',
      );
    }
  }

  Future<void> _processPendingUploads({bool force = false}) =>
      _guardUpload(() => _processPendingUploadsInternal(force: force));

  Future<void> _processPendingUploadsInternal({bool force = false}) async {
    if (_disposed) return;
    if (_uploadProcessBusy) return;
    if (_uploadsPausedForAuth) {
      final retryAt = _authPauseUntil;
      if (retryAt == null || retryAt.isAfter(_now())) return;
      _uploadsPausedForAuth = false;
      _authPauseUntil = null;
      _uploadUnauthorizedLogged = false;
      // ignore: avoid_print
      print(
        '[witrack.screenshots] uploads resumed reason=auth_cooldown_elapsed '
        'retryAt=${retryAt.toIso8601String()} section=${_section?.id ?? 'none'}',
      );
    }
    final user = ref.read(authControllerProvider).user;
    if (user?.token?.isNotEmpty != true) return;
    _uploadProcessBusy = true;
    try {
      final rows = await ref.read(screenshotStoreProvider).getPendingUploads();
      final now = _now();
      for (final row in rows) {
        if (_uploadsPausedForAuth) break;
        if (_activeUploadIds.contains(row.id)) continue;
        final retryAt = _uploadRetryAt[row.id];
        if (!force && retryAt != null && retryAt.isAfter(now)) continue;
        ScreenshotPipelineLog.step(
          row.id,
          '1/6 detected',
          'queued local retry display=${row.displayIndex} bytes=${row.byteSize} '
              'session=${row.sessionId} section=${row.sectionId ?? row.sessionId} savedLocally=yes '
              'objectKeyPresent=${row.s3ObjectKey?.isNotEmpty == true ? 'yes' : 'no'}',
        );
        await _uploadScreenshotRow(row, user!);
      }
    } finally {
      _uploadProcessBusy = false;
    }
  }

  Future<void> _uploadScreenshotRow(
    Screenshot row,
    AuthUser user, {
    Uint8List? pngBytes,
  }) => ScreenshotPipelineLog.inSection(
    row.sectionId ?? row.sessionId,
    () => _uploadScreenshotRowInSection(row, user, pngBytes: pngBytes),
  );

  Future<void> _uploadScreenshotRowInSection(
    Screenshot row,
    AuthUser user, {
    Uint8List? pngBytes,
  }) async {
    if (_uploadsPausedForAuth) return;
    if (user.token?.isNotEmpty != true) {
      ScreenshotPipelineLog.step(
        row.id,
        '6/6 done',
        'status=pending objectKey=${row.s3ObjectKey ?? 'none'} '
            'errorType=StateError reason=no_workinsight_token retry=after_sign_in',
      );
      return;
    }
    final sectionId = row.sectionId ?? row.sessionId;
    final sectionSynced = await ref
        .read(attendanceOutboxWorkerProvider)
        .syncBeforeScreenshot(sectionId, capturedAt: row.takenAt, now: _now());
    if (!sectionSynced) {
      await ref
          .read(screenshotStoreProvider)
          .updateUploadStatus(
            id: row.id,
            status: 'pending',
            s3ObjectKey: row.s3ObjectKey,
          );
      ScreenshotPipelineLog.step(
        row.id,
        '6/6 done',
        'status=pending reason=attendance_section_not_synced section=$sectionId',
      );
      return;
    }
    if (!_activeUploadIds.add(row.id)) return;
    final store = ref.read(screenshotStoreProvider);
    var objectKey = row.s3ObjectKey;
    try {
      final api = ref.read(trackerApiControllerProvider);
      if (objectKey == null || objectKey.isEmpty) {
        final bytes = pngBytes ?? await store.readDecrypted(row);
        if (bytes == null) {
          throw StateError('Local screenshot file is unavailable.');
        }
        final upload = await api.uploadScreenshotToS3(
          user: user,
          screenshotId: row.id,
          sessionId: row.sectionId ?? row.sessionId,
          takenAt: row.takenAt,
          takenDay:
              row.takenDay ?? ScreenshotStore.dayKey(row.takenAt.toLocal()),
          pngBytes: bytes,
          displayIndex: row.displayIndex,
          productivity: _screenshotProductivity(row),
          onObjectUploaded: (key) async {
            objectKey = key;
            await store.updateUploadStatus(
              id: row.id,
              status: 'pending',
              s3ObjectKey: key,
            );
          },
        );
        if (upload == null) {
          ScreenshotPipelineLog.step(
            row.id,
            '6/6 done',
            'status=pending objectKey=none errorType=StateError '
                'reason=no_workinsight_token retry=after_sign_in',
          );
          return;
        }
        objectKey = upload.objectKey;
      } else {
        ScreenshotPipelineLog.step(
          row.id,
          '2/6 sign-request',
          'refresh viewing link reason=stored_object_key tokenPresent=yes',
        );
        final s3Url = await api.getScreenshotUrl(
          user: user,
          objectKey: objectKey,
        );
        ScreenshotPipelineLog.step(
          row.id,
          '3/6 sign-response',
          'viewing link received objectKey=$objectKey',
        );
        ScreenshotPipelineLog.step(
          row.id,
          '4/6 s3-put',
          'skipped reason=object_already_uploaded objectKey=$objectKey',
        );
        await api.saveScreenshotMetadata(
          user: user,
          screenshotId: row.id,
          sessionId: row.sectionId ?? row.sessionId,
          takenAt: row.takenAt,
          takenDay:
              RegExp(r'/(\d{4}-\d{2}-\d{2})/[^/]+$')
                  .firstMatch(objectKey)
                  ?.group(1) ??
              row.takenDay ??
              ScreenshotStore.dayKey(row.takenAt.toLocal()),
          objectKey: objectKey,
          s3Url: s3Url,
          byteSize: row.byteSize,
          displayIndex: row.displayIndex,
          productivity: _screenshotProductivity(row),
        );
      }
      await store.updateUploadStatus(
        id: row.id,
        status: 'uploaded',
        s3ObjectKey: objectKey,
        uploadedAt: DateTime.now().toUtc(),
      );
      _uploadRetryCounts.remove(row.id);
      _uploadRetryAt.remove(row.id);
      ScreenshotPipelineLog.step(
        row.id,
        '6/6 done',
        'status=uploaded objectKey=${objectKey ?? 'none'}',
      );
    } on ScreenshotUploaderUnauthorizedException {
      _uploadsPausedForAuth = true;
      _pausedUploaderToken = user.token;
      _authPauseUntil = _now().add(const Duration(minutes: 5));
      if (!_disposed) {
        state = state.copyWith(
          errorMessage: 'Screenshot uploads are temporarily paused. Retrying in 5 minutes.',
        );
      }
      // ignore: avoid_print
      print(
        '[witrack.screenshots] uploads paused reason=uploader_returned_401 '
        'retryAt=${_authPauseUntil!.toIso8601String()} tokenPresent=yes section=${row.sectionId ?? row.sessionId}',
      );
      ScreenshotPipelineLog.step(
        row.id,
        '6/6 done',
        'status=failed objectKey=${objectKey ?? 'none'} '
            'errorType=ScreenshotUploaderUnauthorizedException '
            'reason=uploader_returned_401 retryAt=${_authPauseUntil!.toIso8601String()}',
      );
      if (!_uploadUnauthorizedLogged) {
        _uploadUnauthorizedLogged = true;
        developer.log(
          'Screenshot uploads paused because the WorkInsight sign-in expired.',
          name: 'witrack.screenshots',
        );
      }
      await store.updateUploadStatus(
        id: row.id,
        status: 'failed',
        s3ObjectKey: objectKey,
      );
    } catch (error) {
      await store.updateUploadStatus(
        id: row.id,
        status: 'failed',
        s3ObjectKey: objectKey,
      );
      final attempts = (_uploadRetryCounts[row.id] ?? 0) + 1;
      _uploadRetryCounts[row.id] = attempts;
      final delaySeconds =
          error is ScreenshotMetadataException && error.statusCode == 422
          ? 3600
          : (30 * (1 << (attempts - 1).clamp(0, 5))).clamp(30, 900).toInt();
      final nextRetry = _now().add(Duration(seconds: delaySeconds));
      _uploadRetryAt[row.id] = nextRetry;
      ScreenshotPipelineLog.step(
        row.id,
        '6/6 done',
        'status=failed objectKey=${objectKey ?? 'none'} '
            'errorType=${error.runtimeType} '
            'reason=${ScreenshotPipelineLog.safeText('$error', secrets: [user.token ?? ''])} '
            'retryAt=${nextRetry.toIso8601String()}',
      );
      developer.log(
        'Screenshot upload deferred for retry: id=${row.id}: ${ScreenshotPipelineLog.safeText('$error', secrets: [user.token ?? ''])}',
        name: 'witrack.screenshots',
        error: ScreenshotPipelineLog.safeText(
          '$error',
          secrets: [user.token ?? ''],
        ),
      );
    } finally {
      _activeUploadIds.remove(row.id);
    }
  }

  Map<String, Object?>? _screenshotProductivity(Screenshot row) {
    try {
      final decoded = jsonDecode(row.metadataJson ?? '');
      if (decoded is! Map) return null;
      final metadata = Map<String, Object?>.from(decoded);
      if (metadata['productivityPercent'] == null) return null;
      return {
        for (final key in const [
          'productivityPercent', 'activeSamples', 'totalSamples',
          'inputPulses', 'appSwitches', 'idleEnters', 'windowStartMs',
          'windowEndMs', 'events', 'apps',
        ])
          if (metadata.containsKey(key)) key: metadata[key],
      };
    } catch (_) {
      return null;
    }
  }

  void _onStatus(TrackingStatusEvent event) {
    if (_sessionId == null) return;
    if (event.status == TrackingStatus.stopped) return;

    final previous = _clock.status;
    if (event.status == TrackingStatus.idle &&
        previous != TrackingStatus.idle) {
      unawaited(
        _closeSection(
              'idle',
              event.at,
              secondsSinceLastInput: event.secondsSinceLastInput,
            ) ??
            Future<void>.value(),
      );
    } else if (event.status == TrackingStatus.paused) {
      unawaited(_closeSection('pause', event.at) ?? Future<void>.value());
      _gap?.markPaused(event.at);
    }
    _clock.transition(event.status, event.at);
    state = state.copyWith(
      status: event.status,
      active: _clock.active,
      idle: _clock.idle,
      paused: _clock.paused,
      errorMessage: event.message,
    );
    if (event.status == TrackingStatus.tracking &&
        (previous == TrackingStatus.idle ||
            previous == TrackingStatus.paused)) {
      _openSection(
        previous == TrackingStatus.idle ? 'idle-return' : 'resume',
        event.at,
      );
    }
    _logCaptureSkipped();

    if (event.status == TrackingStatus.idle &&
        previous != TrackingStatus.idle) {
      unawaited(
        ref
            .read(sessionRepositoryProvider)
            .openIdleInterval(sessionId: _sessionId!, at: event.at),
      );
      // Fire from the status source of truth (not UI listen) so idle toasts
      // always show when the session actually becomes Idle.
      if (ref.read(featureTogglesProvider).isOn(FeatureId.idleNotices)) {
        unawaited(DesktopNotices.showIdle());
      }
      if (_settings.autoPauseOnIdle) {
        unawaited(pause());
      }
    }
    if (previous == TrackingStatus.idle &&
        event.status == TrackingStatus.tracking) {
      unawaited(
        ref
            .read(sessionRepositoryProvider)
            .closeOpenIdleInterval(sessionId: _sessionId!, at: event.at),
      );
    }

    unawaited(
      ref
          .read(sessionRepositoryProvider)
          .updateState(sessionId: _sessionId!, state: event.status.name),
    );
    unawaited(_persistDurations());

    if (_canCapture) {
      _rescheduleScreenshots();
    } else {
      _consoleSummaryTimer?.cancel();
      state = state.copyWith(clearNextScreenshot: true);
    }
  }

  void _onSample(ActivitySampleEvent event) {
    if (_sessionId == null) return;
    _totalBuckets += 1;
    if (event.isActiveSignal) {
      _activeBuckets += 1;
    } else if (event.secondsSinceLastInput >=
        _settings.idleThresholdMinutes * 60) {
      _idleBuckets += 1;
    }
    state = state.copyWith(
      secondsSinceLastInput: event.secondsSinceLastInput,
      isActiveSignal: event.isActiveSignal,
      currentApp: event.foregroundApp ?? state.currentApp,
      activityPercent: _liveProductivity,
    );
    unawaited(
      ref
          .read(sessionRepositoryProvider)
          .addActivitySample(
            sessionId: _sessionId!,
            sampledAt: event.sampledAt,
            secondsSinceLastInput: event.secondsSinceLastInput,
            isActiveSignal: event.isActiveSignal,
            foregroundApp: event.foregroundApp ?? state.currentApp,
          ),
    );
  }

  double get _liveProductivity => _totalBuckets == 0
      ? 0.0
      : ((_activeBuckets +
                    (_settings.excludeIdleFromActive ? 0 : _idleBuckets)) /
                _totalBuckets) *
            100.0;

  void _onApp(ForegroundAppEvent event) {
    if (_sessionId == null) return;
    final title = _settings.collectWindowTitles
        ? safeWindowTitle(event.windowTitle)
        : null;
    _currentApp = event.appName;
    _currentExe = event.exeName;
    _currentWindowTitle = title;
    if (title != null) {
      unawaited(
        ref
            .read(sessionRepositoryProvider)
            .addEvent(
              sessionId: _sessionId!,
              type: 'window_title',
              payload: title,
            ),
      );
    }
    state = state.copyWith(currentApp: event.appName);
    final section = _section;
    if (section != null) {
      final at = event.at.isBefore(section.startedAt)
          ? section.startedAt
          : event.at;
      unawaited(
        _queueTrackingWrite(() async {
          final sessionId = _sessionId;
          if (sessionId == null) return;
          await ref
              .read(sessionRepositoryProvider)
              .openAppUsage(
                sessionId: sessionId,
                appName: event.appName,
                exeName: event.exeName,
                windowTitle: title,
                at: at,
              );
        }),
      );
    }
    unawaited(
      ref
          .read(sessionRepositoryProvider)
          .addEvent(
            sessionId: _sessionId!,
            type: 'foreground',
            payload: event.appName,
          ),
    );
  }

  int _persistTick = 0;

  void _startTicker() {
    _uiTicker?.cancel();
    _persistTick = 0;
    _uiTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = _now();
      final section = _section;
      if (section != null && _clock.status == TrackingStatus.tracking) {
        final midnight = nextAttendanceMidnight(section.startedAt);
        if (!now.isBefore(midnight)) {
          unawaited(
            _closeSection('day-rollover', midnight) ?? Future<void>.value(),
          );
          _openSection('day-rollover', midnight);
        }
      }
      _heartbeatGap(now);
      final before = _clock.snapshotMs();
      _clock.tick(_now());
      final after = _clock.snapshotMs();
      // Skip Riverpod notify when wall-clock produced no accrual (rare / skew).
      if (before['activeMs'] == after['activeMs'] &&
          before['idleMs'] == after['idleMs'] &&
          before['pausedMs'] == after['pausedMs']) {
        return;
      }
      state = state.copyWith(
        active: _clock.active,
        idle: _clock.idle,
        paused: _clock.paused,
      );
      // Persist every 5s — every-second DB writes thrash Drift watches and blink the UI.
      _persistTick++;
      if (_persistTick % 5 == 0 &&
          (_clock.status == TrackingStatus.tracking ||
              _clock.status == TrackingStatus.idle ||
              _clock.status == TrackingStatus.paused)) {
        unawaited(_persistDurations());
        final section = _section;
        if (section != null && _clock.status == TrackingStatus.tracking) {
          unawaited(_writeAttendanceSection(section, _now()));
        }
      }
    });
  }

  void _stopTicker() {
    _uiTicker?.cancel();
    _consoleSummaryTimer?.cancel();
    _uiTicker = null;
  }

  Map<String, int> _segmentDurations() {
    final snapshot = _clock.snapshotMs();
    return {
      for (final key in snapshot.keys)
        key: (snapshot[key]! - _segmentBaseline[key]!)
            .clamp(0, 1 << 62)
            .toInt(),
    };
  }

  Future<void> _persistDurations() async {
    final sessionId = _sessionId;
    if (sessionId == null) return;
    final snap = _segmentDurations();
    await ref
        .read(sessionRepositoryProvider)
        .updateDurations(
          sessionId: sessionId,
          activeMs: snap['activeMs']!,
          idleMs: snap['idleMs']!,
          pausedMs: snap['pausedMs']!,
        );
  }

  void _disposeInternal() {
    _disposed = true;
    _uploadRetryTimer?.cancel();
    _stopTicker();
    _consoleSummaryTimer?.cancel();
    _policyRefreshTimer?.cancel();
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
  }
}

final trackingControllerProvider =
    NotifierProvider<TrackingController, TrackingUiState>(
      TrackingController.new,
    );
