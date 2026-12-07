import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/domain/version/app_version.dart';

void main() {
  test('compares numeric segments and ignores build and suffixes', () {
    final cases = <(String, String, int)>[
      ('1.0', '1.0.0', 0),
      ('1.0.10', '1.0.9', 1),
      ('2.0.0', '1.99.99', 1),
      ('1.2.0-rc.1+7', '1.2+100', 0),
      ('1.0.0', '1.0.1', -1),
    ];
    for (final (left, right, expected) in cases) {
      expect(
        AppVersion.tryParse(left)!.compareTo(AppVersion.tryParse(right)!),
        expected,
        reason: '$left compared with $right',
      );
    }
  });

  test('invalid versions remain unparseable', () {
    for (final value in ['', 'latest', '1..0', '1.0.x', '-1.0.0']) {
      expect(AppVersion.tryParse(value), isNull, reason: value);
    }
  });
}
