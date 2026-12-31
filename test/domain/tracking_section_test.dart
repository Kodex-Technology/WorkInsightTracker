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

  group('SectionGap', () {
    SectionGap gap(GapType type, DateTime at) => SectionGap(
      section: section(),
      type: type,
      startedAt: at,
      inSectionIdleMs: 1000,
      inSectionPausedMs: 2000,
    );
    DateTime min(int minutes) => start.add(Duration(minutes: minutes));

    test('overnight gaps stop at Pakistan midnight', () {
      final beforeMidnight = DateTime.utc(2026, 12, 30, 18, 50);
      final current = gap(GapType.paused, beforeMidnight);
      final returned = DateTime.utc(2026, 12, 31, 5, 26);
      expect(current.endAt(returned), DateTime.utc(2026, 12, 30, 19));
      expect(current.totals(returned), (idleMs: 1000, pausedMs: 602000));
    });

    test('idle gap counts from the backdated last input to the return', () {
      final current = gap(GapType.idle, min(30));
      expect(current.totals(min(40)), (idleMs: 601000, pausedMs: 2000));
    });

    test('manual pause gap is all paused time', () {
      final current = gap(GapType.paused, min(30))..markPaused(min(31));
      expect(current.totals(min(40)), (idleMs: 1000, pausedMs: 602000));
    });

    test('idle then pause splits at the pause time and sums to the gap', () {
      final current = gap(GapType.idle, min(30))..markPaused(min(35));
      current.markPaused(min(37));
      final totals = current.totals(min(40));
      expect(totals, (idleMs: 301000, pausedMs: 302000));
      expect(totals.idleMs + totals.pausedMs - 3000, 600000);
    });

    test('an end before the start or a pause after the end is clamped', () {
      expect(gap(GapType.idle, min(30)).totals(min(20)), (
        idleMs: 1000,
        pausedMs: 2000,
      ));
      final current = gap(GapType.idle, min(30))..markPaused(min(50));
      expect(current.totals(min(40)), (idleMs: 601000, pausedMs: 2000));
    });
  });
}
