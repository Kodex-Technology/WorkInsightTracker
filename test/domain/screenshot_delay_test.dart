import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/domain/tracking/screenshot_delay.dart';

void main() {
  test('1000 draws stay in the inclusive half-to-maximum range', () {
    for (final maximum in [60, 180, 900]) {
      final random = Random(maximum);
      final values = [
        for (var index = 0; index < 1000; index++)
          nextScreenshotDelay(maximum, random).inSeconds,
      ];
      final minimum = (maximum + 1) ~/ 2;
      expect(
        values.every((value) => value >= minimum && value <= maximum),
        isTrue,
      );
      expect(values.toSet(), contains(minimum));
      expect(values.toSet(), contains(maximum));
      expect(values.toSet().length, greaterThan(1));
    }
  });

  test('seeded random generators produce deterministic delays', () {
    final left = Random(42);
    final right = Random(42);
    expect(
      [for (var index = 0; index < 20; index++) nextScreenshotDelay(180, left)],
      [
        for (var index = 0; index < 20; index++)
          nextScreenshotDelay(180, right),
      ],
    );
  });

  test('rejects invalid maximums', () {
    expect(() => nextScreenshotDelay(0, Random(1)), throwsArgumentError);
  });
}
