import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/terminal/terminal_keys.dart';

bool _hasBrackets(String legend) => RegExp(r'[\[\]]').hasMatch(legend);

void main() {
  test('fixed terminal key legends carry no brackets', () {
    for (final legend in [
      for (final key in [...terminalKeyRow, ...terminalKeyDrawer]) key.legend,
      terminalMoreLegend,
    ]) {
      expect(_hasBrackets(legend), isFalse, reason: legend);
    }
  });

  test('kit bracket check rejects the same fixed legend breach', () {
    expect(_hasBrackets('[ENTER]'), isTrue);
  });
}
