import 'package:uuid/uuid.dart';

class TrackingSection {
  TrackingSection({
    required this.startedAt,
    required this.idleBaselineMs,
    required this.pausedBaselineMs,
    this.userId,
    this.projectId,
    this.note,
  }) : id = const Uuid().v4(),
       lastUpdateAt = startedAt;

  final String id;
  final DateTime startedAt;
  final int idleBaselineMs;
  final int pausedBaselineMs;
  final String? userId;
  final String? projectId;
  final String? note;
  DateTime lastUpdateAt;
  int screenshotCount = 0;

  DateTime endAt(DateTime eventAt, {int? secondsSinceLastInput}) {
    var end = secondsSinceLastInput == null
        ? eventAt
        : eventAt.subtract(Duration(seconds: secondsSinceLastInput));
    if (end.isBefore(startedAt)) end = startedAt;
    if (end.isBefore(lastUpdateAt)) end = lastUpdateAt;
    final minimum = startedAt.add(const Duration(seconds: 1));
    return end.isBefore(minimum) ? minimum : end;
  }
}

enum GapType { idle, paused }

/// Idle and/or paused time that follows a closed [TrackingSection]. It belongs
/// to that section: when the gap ends the same section is extended to the gap
/// end and carries the gap's idle / paused milliseconds.
class SectionGap {
  SectionGap({
    required this.section,
    required this.type,
    required this.startedAt,
    this.inSectionIdleMs = 0,
    this.inSectionPausedMs = 0,
    DateTime? heartbeatAt,
  }) : lastHeartbeatAt = heartbeatAt ?? startedAt,
       _pausedAt = type == GapType.paused ? startedAt : null;

  final TrackingSection section;
  final GapType type;
  final DateTime startedAt;

  /// Idle / paused the session clock already counted inside the section.
  final int inSectionIdleMs;
  final int inSectionPausedMs;
  DateTime lastHeartbeatAt;
  DateTime? _pausedAt;

  /// An idle gap turns into a paused gap (auto-pause or manual pause).
  void markPaused(DateTime at) => _pausedAt ??= at;

  DateTime endAt(DateTime at) => at.isBefore(startedAt) ? startedAt : at;

  /// Wall-clock split of the gap ending at [at], plus the in-section deltas.
  ({int idleMs, int pausedMs}) totals(DateTime at) {
    final end = endAt(at);
    var pauseStart = _pausedAt ?? end;
    if (pauseStart.isBefore(startedAt)) pauseStart = startedAt;
    if (pauseStart.isAfter(end)) pauseStart = end;
    return (
      idleMs: inSectionIdleMs + pauseStart.difference(startedAt).inMilliseconds,
      pausedMs: inSectionPausedMs + end.difference(pauseStart).inMilliseconds,
    );
  }
}
