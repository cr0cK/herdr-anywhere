/// Throwaway NAV-P7 golden harness: renders every NAV.html state, Light and
/// Dark, into `app/build/nav_p7_goldens/<STATE>-<light|dark>.png`.
///
/// NOT a CI gate: the filename does not end in `_test.dart`, so `flutter test`
/// never picks it up. Run it explicitly from `app/`:
///
///   systemd-run --user --scope -p MemoryMax=16G -p MemorySwapMax=0 -- \
///     flutter test -j 1 test/nav_goldens/render_all.dart
///
/// Narrow with `NAV_GOLDENS_ONLY=<regex on the state id>`.
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'feed_states.dart';
import 'machines_states.dart';
import 'shot.dart';

void main() {
  final only = Platform.environment['NAV_GOLDENS_ONLY'];
  final filter = only == null ? null : RegExp(only);
  final states = <NavState>[...machineStates, ...feedStates];

  setUpAll(() async {
    WidgetsApp.debugAllowBannerOverride = false;
    await loadFonts();
    await prepareKey();
  });

  for (final s in states) {
    if (filter != null && !filter.hasMatch(s.id)) continue;
    for (final b in Brightness.values) {
      testWidgets('${s.id}-${b.name}', (tester) async {
        await s.build(tester, b, s.size);
        await capture(tester, '${s.id}-${b.name}');
        final err = tester.takeException();
        if (err != null) {
          File('${outDir.path}/${s.id}-${b.name}.error.txt')
              .writeAsStringSync('$err');
        }
      });
    }
  }
}
