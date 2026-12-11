/// Throwaway NAV-P7 golden harness: capture plumbing (fonts, viewport, PNG).
///
/// NOT a CI gate. Run explicitly, see `render_all.dart`.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

const Size portrait = Size(390, 780);
const Size landscape = Size(844, 390);
const Size tablet = Size(1024, 768);

/// One mockup state: its viewport and how to build it for a [Brightness].
class NavState {
  const NavState(this.id, this.size, this.build);
  final String id;
  final Size size;
  final Future<void> Function(
    WidgetTester tester,
    Brightness brightness,
    Size size,
  )
  build;
}

final GlobalKey shotKey = GlobalKey(debugLabel: 'nav-golden');

/// Directory the PNG files land in (untracked: `app/build/` is gitignored).
Directory get outDir {
  final dir = Directory('build/nav_p7_goldens')..createSync(recursive: true);
  return dir;
}

/// Loads the bundled Inter / JetBrains Mono / Material Icons the way the app
/// ships them, so text renders with real metrics instead of test squares.
Future<void> loadFonts() async {
  Future<void> load(String family, List<File> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
    await loader.load();
  }

  File asset(String n) => File('assets/fonts/$n');
  await load('Inter', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
      asset('Inter-$w.ttf'),
  ]);
  await load('JetBrains Mono', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
      asset('JetBrainsMonoNL-$w.ttf'),
  ]);
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    final otf = File(
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (otf.existsSync()) await load('MaterialIcons', [otf]);
  }
}

/// The app's own theme wiring, forced to [brightness].
ThemeData themeFor(Brightness b) =>
    b == Brightness.dark ? HerdrTheme.dark() : HerdrTheme.light();

Widget themed(Brightness b, Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: HerdrTheme.light(),
  darkTheme: HerdrTheme.dark(),
  themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
  themeAnimationDuration: Duration.zero,
  scrollBehavior: const HerdrScrollBehavior(),
  home: home,
);

/// Pumps [app] inside the capture boundary at [size] (dpr 1) and settles.
Future<void> pumpShot(
  WidgetTester tester,
  Widget app,
  Size size,
  Brightness brightness,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.platformBrightnessTestValue = brightness;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  await tester.pumpWidget(RepaintBoundary(key: shotKey, child: app));
  await tester.pumpAndSettle();
}

/// Writes the capture boundary to `<outDir>/<name>.png`.
Future<void> capture(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(shotKey),
    );
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${outDir.path}/$name.png')
        .writeAsBytesSync(data!.buffer.asUint8List());
  });
}
