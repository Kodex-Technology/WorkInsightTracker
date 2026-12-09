import 'package:witrack/data/database/app_database.dart';

/// Returns null for titles that could contain a URL, before they are stored.
String? safeWindowTitle(String? title) {
  if (title == null) return null;
  final normalized = title.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (normalized.isEmpty ||
      RegExp(
        r'(?:\b[a-z][a-z0-9+.-]*:[^\s]|www\.|\[[0-9a-f:]+\](?::\d+)?|(?:[0-9a-f]{0,4}:){2,}[0-9a-f]{0,4}|\b(?:localhost|(?:\d{1,3}\.){3}\d{1,3})(?::\d+)?(?:/|\b)|[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)+)',
        caseSensitive: false,
        unicode: true,
      ).hasMatch(normalized)) {
    return null;
  }
  final chars = normalized.runes;
  return chars.length > 500
      ? String.fromCharCodes(chars.take(500))
      : normalized;
}

List<Map<String, Object?>> sectionActivity({
  required List<AppUsageInterval> intervals,
  required DateTime start,
  required DateTime activeEnd,
  required int idleMs,
  required int pausedMs,
  required bool collectWindowTitles,
  void Function()? onExcess,
}) {
  final totals = <(String, String?, String?), int>{};
  for (final interval in intervals) {
    final from = interval.startedAt.isAfter(start) ? interval.startedAt : start;
    final end = interval.endedAt;
    final to = end != null && end.isBefore(activeEnd) ? end : activeEnd;
    final ms = to.difference(from).inMilliseconds;
    if (ms <= 0) continue;
    final name = interval.appName.trim().isEmpty ? 'Unknown' : interval.appName;
    final exe = interval.exeName?.trim();
    final key = (
      name,
      exe == null || exe.isEmpty ? null : exe,
      collectWindowTitles ? safeWindowTitle(interval.windowTitle) : null,
    );
    totals[key] = (totals[key] ?? 0) + ms;
  }
  final entries = totals.entries
      .map((entry) => (key: entry.key, seconds: entry.value ~/ 1000))
      .where((entry) => entry.seconds > 0)
      .toList();
  int compare(
    ({(String, String?, String?) key, int seconds}) a,
    ({(String, String?, String?) key, int seconds}) b,
  ) {
    final duration = b.seconds.compareTo(a.seconds);
    if (duration != 0) return duration;
    final name = a.key.$1.compareTo(b.key.$1);
    if (name != 0) return name;
    final exe = (a.key.$2 ?? '').compareTo(b.key.$2 ?? '');
    return exe != 0 ? exe : (a.key.$3 ?? '').compareTo(b.key.$3 ?? '');
  }

  entries.sort(compare);
  final maxSeconds =
      ((activeEnd.millisecondsSinceEpoch ~/ 1000 -
                      start.millisecondsSinceEpoch ~/ 1000) *
                  1000 -
              idleMs -
              pausedMs)
          .clamp(0, 1 << 62) ~/
      1000;
  final sum = entries.fold<int>(0, (value, entry) => value + entry.seconds);
  if (sum > maxSeconds) {
    onExcess?.call();
    for (var i = 0; i < entries.length; i++) {
      entries[i] = (
        key: entries[i].key,
        seconds: entries[i].seconds * maxSeconds ~/ sum,
      );
    }
    entries.removeWhere((entry) => entry.seconds == 0);
    entries.sort(compare);
  }
  if (entries.length > 300) {
    final remainder = entries
        .skip(299)
        .fold<int>(0, (value, entry) => value + entry.seconds);
    entries.removeRange(299, entries.length);
    final otherIndex = entries.indexWhere(
      (entry) => entry.key == ('Other', null, null),
    );
    if (otherIndex < 0) {
      entries.add((key: ('Other', null, null), seconds: remainder));
    } else {
      final other = entries[otherIndex];
      entries[otherIndex] = (
        key: other.key,
        seconds: other.seconds + remainder,
      );
    }
    entries.sort(compare);
  }
  return [
    for (final entry in entries)
      {
        'appName': entry.key.$1,
        'appId': entry.key.$2,
        'windowTitle': entry.key.$3,
        'durationSec': entry.seconds,
      },
  ];
}
