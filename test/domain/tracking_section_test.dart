import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/domain/tracking/tracking_section.dart';
import 'package:witrack/domain/tracking/tracking_state.dart';
import 'package:witrack/platform/tracking_engine.dart';

void main() {
  final start = DateTime.utc(2026, 12, 3, 10);
  TrackingSection section() => TrackingSection(
    startedAt: start,
    idleBaselineMs: 120000,
    pausedBaselineMs: 60000,
  );

  test('idle end uses last input and clamps to start and latest interval', () {
    final current = section();
    final at = start.add(const Duration(minutes: 5));
    expect(
      current.endAt(at, secondsSinceLastInput: 60),
      start.add(const Duration(minutes: 4)),
    );
    expect(
      current.endAt(at, secondsSinceLastInput: 600),
      start.add(const Duration(seconds: 1)),
    );
    current.lastUpdateAt = start.add(const Duration(minutes: 3));
    expect(current.endAt(at, secondsSinceLastInput: 240), current.lastUpdateAt);
  });

  test(
    'missing idle age falls back to event time; close has positive epochs',
    () {
      const duration = Duration(milliseconds: 100);
      final current = section();
      final event = TrackingStatusEvent(
        status: TrackingStatus.idle,
        at: start.add(const Duration(minutes: 2)),
      );
      expect(event.secondsSinceLastInput, isNull);
      expect(current.endAt(event.at), event.at);
      expect(
        current.endAt(start.add(duration)).millisecondsSinceEpoch ~/ 1000,
        start.millisecondsSinceEpoch ~/ 1000 + 1,
      );
      current.lastUpdateAt = event.at.add(const Duration(minutes: 1));
      expect(current.endAt(event.at), current.lastUpdateAt);
      expect(section().id, isNot(current.id));
      expect(
        current.id,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    },
  );
}
