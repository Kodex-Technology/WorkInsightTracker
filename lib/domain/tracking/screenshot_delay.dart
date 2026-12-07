import 'dart:math';

Duration nextScreenshotDelay(int maxSeconds, Random random) {
  if (maxSeconds <= 0) {
    throw ArgumentError.value(maxSeconds, 'maxSeconds', 'Must be positive.');
  }
  final minimum = (maxSeconds + 1) ~/ 2;
  return Duration(seconds: minimum + random.nextInt(maxSeconds - minimum + 1));
}
