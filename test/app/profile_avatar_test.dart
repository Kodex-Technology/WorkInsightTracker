import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/features/shell/app_shell.dart';

void main() {
  testWidgets('missing and invalid profile images show the fallback', (
    tester,
  ) async {
    for (final value in [null, '', 'not-a-url']) {
      await tester.pumpWidget(
        MaterialApp(home: ProfileAvatar(imageUrl: value)),
      );
      final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
      expect(avatar.foregroundImage, isNull);
      expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    }
  });

  testWidgets('profile image uses the URL and falls back when loading fails', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileAvatar(imageUrl: 'https://example.test/profile.png'),
      ),
    );
    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    expect(
      avatar.foregroundImage,
      const NetworkImage('https://example.test/profile.png'),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<CircleAvatar>(find.byType(CircleAvatar)).foregroundImage,
      isNull,
    );
    expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileAvatar(imageUrl: 'https://example.test/new-profile.png'),
      ),
    );
    expect(
      tester.widget<CircleAvatar>(find.byType(CircleAvatar)).foregroundImage,
      const NetworkImage('https://example.test/new-profile.png'),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
