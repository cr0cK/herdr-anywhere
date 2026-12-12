import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/terminal/ansi_parser.dart' as ansi;
import 'package:herdr_anywhere/src/terminal/readable_line.dart';
import 'package:herdr_anywhere/src/terminal/terminal_gestures.dart';
import 'package:herdr_anywhere/src/terminal/terminal_output.dart';
import 'package:herdr_anywhere/src/terminal/terminal_settings.dart';
import 'package:herdr_anywhere/src/terminal/terminal_viewport.dart';
import 'package:material_ui/material_ui.dart';

import '../nav_goldens/shot.dart';

const _surface = ValueKey('terminal capture');
const _view = ValueKey('viewport');

TerminalDocument _document(
  String text, {
  TerminalMode mode = TerminalMode.readable,
  int revision = 1,
  bool limit = false,
  List<ansi.AnsiLine>? parsed,
}) => TerminalDocument(
  mode: mode,
  text: text,
  lines: parsed ?? ansi.parseAnsi(text),
  depth: mode == TerminalMode.raw
      ? null
      : limit
      ? 1000
      : 400,
  truncated: limit,
  revision: revision,
);

Widget _app(
  Brightness theme,
  TerminalDocument document, {
  bool inline = false,
  double fontSize = 11,
  ValueChanged<double>? zoom,
  ValueChanged<bool>? selection,
  VoidCallback? history,
}) => themed(
  theme,
  Scaffold(
    body: RepaintBoundary(
      key: _surface,
      child: TerminalViewport(
        key: _view,
        document: document,
        textSize: fontSize,
        inline: inline,
        onFontSizeChanged: zoom ?? (_) {},
        onSelectionChanged: selection ?? (_) {},
        onHistoryTop: history ?? () {},
      ),
    ),
  ),
);

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Finder _row(String text) => find.byWidgetPredicate(
  (widget) => widget is Text && widget.textSpan?.toPlainText() == text,
);

ScrollPosition _position(WidgetTester tester, Axis axis) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byKey(_view),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Scrollable && axisDirectionToAxis(w.axisDirection) == axis,
        ),
      ),
    )
    .position;

String _numbered(int start, int end) =>
    [for (var i = start; i < end; i++) 'TERMINAL LINE $i'].join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFonts);

  final fixtures =
      Directory('test/terminal/fixtures')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.ansi'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final theme in Brightness.values) {
    for (final (mode, width) in [
      (TerminalMode.readable, 360.0),
      (TerminalMode.readable, 412.0),
      (TerminalMode.raw, 412.0),
    ]) {
      for (final fixture in fixtures) {
        final name = fixture.uri.pathSegments.last.replaceFirst('.ansi', '');
        testWidgets('$name ${mode.name} ${width.toInt()} ${theme.name}', (
          tester,
        ) async {
          _size(tester, Size(width, 420));
          final document = _document(fixture.readAsStringSync(), mode: mode);
          await tester.pumpWidget(_app(theme, document));
          await tester.pumpAndSettle();
          final viewport = find.byKey(_view);
          final rows = find.descendant(
            of: viewport,
            matching: find.byType(AnsiLine),
          );
          expect(rows, findsWidgets);
          expect(rows.evaluate().length, lessThan(40));
          expect(_position(tester, Axis.vertical).pixels, 0);
          if (mode == TerminalMode.readable) {
            final sample = tester.widget<Text>(
              find.descendant(of: rows.first, matching: find.byType(Text)),
            );
            final painter = TextPainter(
              text: TextSpan(text: '0', style: sample.style),
              textDirection: TextDirection.ltr,
            )..layout();
            final columns = ((width - 20) / painter.width).floor();
            painter.dispose();
            final expected = document.lines.reversed.expand(
              (line) => shapeReadableLine(line, columns).reversed,
            );
            final texts = tester
                .widgetList<Text>(
                  find.descendant(of: viewport, matching: find.byType(Text)),
                )
                .map((text) => text.textSpan!.toPlainText());
            expect(
              texts,
              expected
                  .take(texts.length)
                  .map(
                    (row) => row.line.text.isEmpty ? '\u200b' : row.line.text,
                  ),
            );
          }
          await expectLater(
            find.byKey(_surface),
            matchesGoldenFile(
              'goldens/corpus/$name-${mode.name}-${width.toInt()}-${theme.name}.png',
            ),
          );
        });
      }
    }

    testWidgets(
      'RAW has a fixed grid, keeps trailing spaces, and pans (${theme.name})',
      (tester) async {
        _size(tester, const Size(360, 270));
        final wide = List.filled(110, '0123456789').join();
        final doc = _document(
          '${_numbered(0, 40)}\n$wide\n0000|\n中🙂|\né\uE10000|  ',
          mode: TerminalMode.raw,
        );
        await tester.pumpWidget(_app(theme, doc));
        await tester.pumpAndSettle();
        expect(_row(wide), findsOneWidget);
        expect(_row('é 00|  '), findsOneWidget);
        double column(String text) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: _row(text), matching: find.byType(RichText)),
          );
          final index = paragraph.text
              .toPlainText(includeSemanticsLabels: false)
              .indexOf('|');
          return paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: index, extentOffset: index + 1),
              )
              .single
              .left;
        }

        expect(column('中🙂|'), closeTo(column('0000|'), 0.1));
        expect(column('é 00|  '), closeTo(column('0000|'), 0.1));
        final horizontal = _position(tester, Axis.horizontal);
        final vertical = _position(tester, Axis.vertical);
        expect(horizontal.pixels, 0);
        expect(vertical.pixels, 0);
        final first = await tester.startGesture(
          const Offset(198, 111),
          pointer: 1,
        );
        await first.moveBy(const Offset(-75, 58));
        await first.moveBy(const Offset(-30, 25));
        await tester.pump();
        expect(horizontal.pixels, greaterThan(0));
        expect(vertical.pixels, greaterThan(0));
        final second = await tester.startGesture(
          const Offset(119, 205),
          pointer: 2,
        );
        final offset = Offset(horizontal.pixels, vertical.pixels);
        await first.moveBy(const Offset(-8, 8));
        await tester.pump();
        expect(Offset(horizontal.pixels, vertical.pixels), offset);
        await second.cancel();
        await first.up();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Readable follows the tail or keeps its visible line (${theme.name})',
      (tester) async {
        _size(tester, const Size(360, 240));
        await tester.pumpWidget(_app(theme, _document(_numbered(0, 50))));
        await tester.pumpAndSettle();
        final scroll = _position(tester, Axis.vertical);
        await tester.pumpWidget(
          _app(theme, _document(_numbered(0, 52), revision: 2)),
        );
        await tester.pumpAndSettle();
        expect(scroll.pixels, 0);
        expect(_row('TERMINAL LINE 51'), findsOneWidget);
        await tester.drag(find.byKey(_view), const Offset(0, 150));
        await tester.pumpAndSettle();
        expect(find.byType(TerminalTailChip), findsOneWidget);
        final before = tester.getTopLeft(_row('TERMINAL LINE 33')).dy;
        await tester.pumpWidget(
          _app(theme, _document(_numbered(0, 54), revision: 3)),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(_row('TERMINAL LINE 33')).dy,
          closeTo(before, 0.1),
        );
        expect(find.text('NEW'), findsOneWidget);
        final distance = scroll.pixels;
        await tester.pumpWidget(
          _app(theme, _document(_numbered(200, 254), revision: 4)),
        );
        await tester.pumpAndSettle();
        expect(scroll.pixels, closeTo(distance, 0.1));
        await tester.pumpWidget(
          _app(theme, _document(_numbered(40, 254), revision: 5)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('BOTTOM'));
        await tester.pumpAndSettle();
        expect(scroll.pixels, 0);
        expect(find.byType(TerminalTailChip), findsNothing);
      },
    );

    testWidgets(
      'history anchors through repeated lines and clamps a rolled anchor (${theme.name})',
      (tester) async {
        expect(
          alignTerminalAnchor(
            'a b c x a b c'.split(' '),
            'a b c'.split(' '),
            5,
          ),
          1,
        );
        final old = _numbered(0, 60);
        _size(tester, const Size(360, 240));
        await tester.pumpWidget(_app(theme, _document(old)));
        await tester.pumpAndSettle();
        final scroll = _position(tester, Axis.vertical);
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          _app(theme, _document(_numbered(20, 60), limit: true)),
        );
        await tester.pumpAndSettle();
        expect(find.text(terminalHistoryLimitLabel), findsOneWidget);
        expect(scroll.pixels, closeTo(scroll.maxScrollExtent, 0.1));
      },
    );

    testWidgets(
      'select all copies logical lines from only built rows (${theme.name})',
      (tester) async {
        _size(tester, const Size(180, 215));
        String? clipboard;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final selections = <bool>[];
        const logical = '   WRAPPED TEXT cell cell cell cell cell cell';
        await tester.pumpWidget(
          _app(
            theme,
            _document('${_numbered(0, 60)}\n$logical   \nend   '),
            selection: selections.add,
          ),
        );
        await tester.pumpAndSettle();
        final region = tester
            .state<SelectionAreaState>(find.byType(SelectionArea))
            .selectableRegion;
        region.selectAll();
        await tester.pump();
        expect(selections.last, isTrue);
        Actions.invoke(
          tester.element(_row('end')),
          CopySelectionTextIntent.copy,
        );
        region.clearSelection();
        await tester.pump();
        expect(clipboard, endsWith('$logical\nend'));
        expect(clipboard, isNot(contains('TERMINAL LINE 0\n')));
        expect(selections.last, isFalse);
      },
    );

    testWidgets(
      'HTTP and OSC 8 links open through the external launcher (${theme.name})',
      (tester) async {
        _size(tester, const Size(360, 180));
        const text =
            '\x1b]8;;https://example.com/osc\x1b\\OSC\x1b]8;;\x1b\\\nhttps://example.com/literal';
        final lines = (await tester.runAsync(() => parseTerminalOutput(text)))!;
        final urls = <String>[];
        const channel = MethodChannel('plugins.flutter.io/url_launcher');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'launch');
          urls.add((call.arguments as Map)['url'] as String);
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(_app(theme, _document(text, parsed: lines)));
        await tester.pumpAndSettle();
        for (final label in ['OSC', 'https://example.com/literal']) {
          final row = _row(label);
          await tester.tapAt(tester.getTopLeft(row) + const Offset(8, 6));
          await tester.pump();
        }
        expect(urls, [
          'https://example.com/osc',
          'https://example.com/literal',
        ]);
      },
    );

    testWidgets(
      'swipe wins a same-event tie, cancellation releases the gesture (${theme.name})',
      (tester) async {
        final gestures = <String>[];
        await tester.pumpWidget(
          themed(
            theme,
            TerminalGestureHost(
              onSwipePrevious: () => gestures.add('swipe'),
              onPinch: (_, _, _) => gestures.add('pinch'),
              onPinchEnd: () => gestures.add('end'),
              onScrollLock: (locked) => gestures.add('$locked'),
              child: const SizedBox.expand(),
            ),
          ),
        );
        final first = await tester.startGesture(
          const Offset(90, 100),
          pointer: 1,
        );
        final second = await tester.startGesture(
          const Offset(190, 100),
          pointer: 2,
        );
        await second.moveBy(const Offset(100, 0));
        await first.cancel();
        await second.up();
        expect(gestures, ['true', 'swipe', 'false']);
        final third = await tester.startGesture(
          const Offset(90, 100),
          pointer: 3,
        );
        final fourth = await tester.startGesture(
          const Offset(190, 100),
          pointer: 4,
        );
        await fourth.moveBy(const Offset(30, 0));
        await fourth.moveBy(const Offset(100, 0));
        await fourth.cancel();
        await third.up();
        expect(gestures, [
          'true',
          'swipe',
          'false',
          'true',
          'pinch',
          'pinch',
          'end',
          'false',
        ]);
      },
    );

    testWidgets('pinch snaps and persists, inline ignores it (${theme.name})', (
      tester,
    ) async {
      _size(tester, const Size(360, 240));
      const channel = MethodChannel('herdr_anywhere/terminal');
      final messenger = tester.binding.defaultBinaryMessenger;
      int? size;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'writeSize') size = call.arguments as int;
        return call.method == 'readSize' ? size : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final settings = TerminalSettings();
      addTearDown(settings.dispose);
      final doc = _document(_numbered(0, 40));
      Future<void> pinch() async {
        final a = await tester.startGesture(const Offset(60, 170), pointer: 8);
        final b = await tester.startGesture(const Offset(160, 170), pointer: 9);
        await b.moveBy(const Offset(24, 0));
        await tester.pump();
        await b.up();
        await a.up();
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        _app(theme, doc, inline: true, zoom: settings.finishPinch),
      );
      await pinch();
      expect(size, isNull);
      await tester.pumpWidget(_app(theme, doc, zoom: settings.finishPinch));
      await pinch();
      expect(settings.fontSize, 13);
      expect(size, 13);
      final restarted = TerminalSettings();
      addTearDown(restarted.dispose);
      await tester.pump();
      expect(restarted.fontSize, 13);
    });
  }
}
