import 'package:uuid/uuid.dart';

class TrackingSection {
  TrackingSection({
    required this.startedAt,
    required this.idleBaselineMs,
    required this.pausedBaselineMs,
  }) : id = const Uuid().v4(),
       lastUpdateAt = startedAt;

  final String id;
  final DateTime startedAt;
  final int idleBaselineMs;
  final int pausedBaselineMs;
  DateTime lastUpdateAt;
  int screenshotCount = 0;
  Future<void> pending = Future.value();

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
