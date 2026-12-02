// Captures the states of the feed page at the 375 viewport, in both themes, into
// shots/<STATE>.<theme>.375.png, as HANDOFF.md asks.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/studio_eval/data.dart';
import 'package:herdr_anywhere/src/studio_eval/feed_page.dart';
import 'package:herdr_anywhere/src/studio_eval/tokens.dart';

/// The directory that holds HANDOFF.md.
const bundle = String.fromEnvironment(
  'STUDIO_BUNDLE',
  defaultValue:
      '/tmp/claude-1000/-home-alexis-workspace-studio/459d53e0-d8c1-4b18-962b-67df51a8b77d/scratchpad/hof-p3/bundle',
);

const states = ['FEED-BY-WS', 'FEED-SHELLS', 'FEED-SYNC-ERR', 'NAV-HOME-EMPTY'];
const viewportId = '375';
const width = 375.0;
const height = 812.0;

// One FontLoader per file: a loader given several files of one family does not
// return in a widget test.
Future<void> loadFonts(WidgetTester tester, Map<String, List<String>> filesByFamily) async {
  for (final entry in filesByFamily.entries) {
    for (final file in entry.value) {
      final loader = FontLoader(entry.key)
        ..addFont(Future.value(ByteData.sublistView(File(file).readAsBytesSync())));
      await tester.runAsync(loader.load);
    }
  }
}

Future<void> capture(
  WidgetTester tester, {
  required Widget page,
  required String name,
  required double width,
  required double height,
}) async {
  final key = GlobalKey();
  tester.view.physicalSize = Size(width * 2, height * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(RepaintBoundary(key: key, child: page));
  await tester.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    expect(image.width, (width * 2).round());
    expect(image.height, (height * 2).round());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory('shots').createSync(recursive: true);
    File('shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Map<String, dynamic> readJson(String path) =>
    jsonDecode(File('$bundle/$path').readAsStringSync()) as Map<String, dynamic>;

void main() {
  final fixtures = Fixtures.fromJson({
    for (final entity in ['workspace', 'agent', 'shell', 'pane', 'host'])
      entity: readJson('data/$entity.json'),
  });
  final feedStates = {
    for (final s in readJson('pages/feed.json')['states'] as List)
      (s as Map<String, dynamic>)['id'] as String: FeedState.fromJson(s),
  };

  for (final id in states) {
    for (final (theme, colors) in [('light', StudioColors.light), ('dark', StudioColors.dark)]) {
      testWidgets('$id $theme $viewportId', (tester) async {
        await loadFonts(tester, {
          'Inter': [
            '$bundle/tokens/fonts/Inter-Regular.ttf',
            '$bundle/tokens/fonts/Inter-Medium.ttf',
            '$bundle/tokens/fonts/Inter-SemiBold.ttf',
            '$bundle/tokens/fonts/Inter-Bold.ttf',
          ],
          'JetBrains Mono': ['$bundle/tokens/fonts/JetBrainsMonoNL-Regular.ttf'],
        });
        await capture(
          tester,
          page: FeedPage(state: feedStates[id]!, fixtures: fixtures, colors: colors),
          name: '$id.$theme.$viewportId',
          width: width,
          height: height,
        );
      });
    }
  }
}
