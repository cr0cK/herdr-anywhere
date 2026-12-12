import 'package:flutter_test/flutter_test.dart';

/// Let the real terminal parser isolate finish while widget timers stay fake.
Future<void> expectRenderedTerminalText(
  WidgetTester tester,
  String text,
) async {
  final finder = find.textContaining(text);
  final deadline = Stopwatch()..start();
  while (finder.evaluate().isEmpty &&
      deadline.elapsed < const Duration(seconds: 3)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}
