import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/domain/tracking/section_activity.dart';

void main() {
  final start = DateTime.utc(2026, 1, 1);
  AppUsageInterval interval(
    String app,
    int fromMs,
    int? toMs, {
    String? exe,
    String? title,
  }) => AppUsageInterval(
    id: 1,
    sessionId: 'segment',
    appName: app,
    exeName: exe,
    windowTitle: title,
    startedAt: start.add(Duration(milliseconds: fromMs)),
    endedAt: toMs == null ? null : start.add(Duration(milliseconds: toMs)),
  );
  List<Map<String, Object?>> aggregate(
    List<AppUsageInterval> intervals, {
    int seconds = 10,
    int idleMs = 0,
    int pausedMs = 0,
    bool titles = true,
    void Function()? onExcess,
  }) => sectionActivity(
    intervals: intervals,
    start: start,
    activeEnd: start.add(Duration(seconds: seconds)),
    idleMs: idleMs,
    pausedMs: pausedMs,
    collectWindowTitles: titles,
    onExcess: onExcess,
  );

  test('clips both edges, merges visits and includes an open interval', () {
    expect(
      aggregate([
        interval('A', -2000, 2000, exe: 'a', title: ' Work  item '),
        interval('B', 2000, 4000),
        interval('A', 4000, 7000, exe: 'a', title: 'Work item'),
        interval('A', 7000, null, exe: 'a', title: 'Work item'),
      ]),
      [
        {
          'appName': 'A',
          'appId': 'a',
          'windowTitle': 'Work item',
          'durationSec': 8,
        },
        {'appName': 'B', 'appId': null, 'windowTitle': null, 'durationSec': 2},
      ],
    );
    expect(aggregate([interval('A', 8000, 12000)]).single['durationSec'], 2);
  });

  test(
    'titles off merges apps, truncates titles and drops short intervals',
    () {
      final longTitle = List.filled(501, 'x').join();
      final visits = [
        interval('A', 0, 2000, title: longTitle),
        interval('A', 2000, 4000, title: 'different'),
        interval('B', 4000, 4500),
      ];
      expect(aggregate(visits, titles: false), [
        {'appName': 'A', 'appId': null, 'windowTitle': null, 'durationSec': 4},
      ]);
      expect(
        aggregate(visits).map((entry) => entry['windowTitle']),
        contains(longTitle.substring(0, 500)),
      );
      expect(safeWindowTitle('Visit https://example.test/secret'), isNull);
      expect(safeWindowTitle('example.test'), isNull);
      expect(safeWindowTitle('例子.中国'), isNull);
      expect(safeWindowTitle('2001:db8::1'), isNull);
      expect(safeWindowTitle('custom:resource'), isNull);
    },
  );

  test('caps entries and combines the remainder', () {
    final entries = aggregate([
      for (var i = 0; i < 305; i++)
        interval('App $i', i * 1000, (i + 1) * 1000),
    ], seconds: 305);
    expect(entries, hasLength(300));
    expect(
      entries.singleWhere(
        (entry) => entry['appName'] == 'Other',
      )['durationSec'],
      6,
    );
  });

  test('bounds overlap by active time excluding idle and paused', () {
    var warned = false;
    final entries = aggregate(
      [interval('A', 0, 10000), interval('B', 0, 10000)],
      idleMs: 2000,
      pausedMs: 3000,
      onExcess: () => warned = true,
    );
    expect(warned, isTrue);
    expect(
      entries.fold<int>(0, (sum, e) => sum + (e['durationSec'] as int)),
      lessThanOrEqualTo(5),
    );
  });
}
