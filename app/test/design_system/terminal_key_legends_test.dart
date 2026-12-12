import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/terminal/terminal_keys.dart';
import 'package:material_ui/material_ui.dart' show Brightness;

import '../navigation/feed_shell_screen_test.dart' show withTerminalKeyDrawer;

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

  for (final theme in Brightness.values) {
    testWidgets(
      'rendered fixed terminal keys carry no brackets (${theme.name})',
      (tester) async {
        await withTerminalKeyDrawer(tester, theme, () {
          Finder row(HerdrKeyRowKind kind) => find.byWidgetPredicate(
            (widget) => widget is HerdrKeyRow && widget.kind == kind,
          );
          expect(row(HerdrKeyRowKind.keys), findsOneWidget);
          expect(row(HerdrKeyRowKind.drawer), findsOneWidget);
          final allChips = find.byType(HerdrKeyChip);
          final replies = find.descendant(
            of: row(HerdrKeyRowKind.replies),
            matching: allChips,
          );
          expect(replies, findsWidgets);
          final replyChips = tester.widgetList<HerdrKeyChip>(replies).toSet();
          final keyChips = tester
              .widgetList<HerdrKeyChip>(allChips)
              .where((chip) => !replyChips.contains(chip));
          expect(keyChips, isNotEmpty);
          for (final chip in keyChips) {
            expect(_hasBrackets(chip.label), isFalse, reason: chip.label);
          }
        });
      },
    );
  }
}
