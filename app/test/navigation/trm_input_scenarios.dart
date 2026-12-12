part of 'feed_shell_screen_test.dart';

final _replyRow = find.byWidgetPredicate(
  (widget) => widget is HerdrKeyRow && widget.kind == HerdrKeyRowKind.replies,
);
final _drawer = find.byWidgetPredicate(
  (widget) => widget is HerdrKeyRow && widget.kind == HerdrKeyRowKind.drawer,
);
final _composer = find.byType(TextField);
final _send = find.text('SEND');

Finder _keyChip(String label) => find.byWidgetPredicate(
  (widget) => widget is HerdrKeyChip && widget.label == label,
);

bool _chipEnabled(WidgetTester tester, String label) =>
    tester.widget<HerdrKeyChip>(_keyChip(label)).onPressed != null;

const _beforeDispatch = HerdrTransportError(
  kind: HerdrTransportErrorKind.notConnected,
  message: 'Connection generation changed before RPC admission.',
  isRetryable: false,
);
const _afterDispatch = HerdrTransportError(
  kind: HerdrTransportErrorKind.sshError,
  message: 'Channel open failed.',
  isRetryable: false,
  isOutcomeUnknown: true,
);
const _hostRejected = HerdrRpcError(
  code: 'invalid_state',
  message: 'Host error.',
);
const _replyLabel = '1 Run';
String _numberedPrompt([
  String command = 'run tests',
  String selector = '❯',
  String? continuation,
]) =>
    '╭───────────────────╮\n'
    '│ $command\n'
    '│ Continue?\n'
    '│ $selector 1. Run\n'
    '│   2. Skip\n'
    '${continuation == null ? '' : '│      $continuation\n'}'
    '╰───────────────────╯';

Future<_TerminalScenario> _inputScene(
  WidgetTester tester,
  Brightness theme, {
  bool blocked = false,
  bool inline = false,
  Size size = shot.portrait,
  String? agentText,
}) async {
  SharedPreferences.setMockInitialValues({});
  final scene = _TerminalScenario(
    status: blocked ? AgentStatus.blocked : AgentStatus.working,
    agentText: agentText ?? (blocked ? _numberedPrompt() : null),
  );
  await scene.start();
  if (inline) {
    scene.store.expandPane(_terminalAgent);
  } else if (size == shot.landscape) {
    scene.store.setFocusedDetailPane(_terminalAgent);
  } else {
    scene.store.openFullscreenPane(_terminalAgent);
  }
  await scene.show(tester, theme, size: size);
  return scene;
}

Future<void> withTerminalKeyDrawer(
  WidgetTester tester,
  Brightness theme,
  void Function() verify,
) async {
  await _inputScene(tester, theme, blocked: true);
  final keyRow = tester.widget<HerdrKeyRow>(
    find.byWidgetPredicate(
      (widget) => widget is HerdrKeyRow && widget.kind == HerdrKeyRowKind.keys,
    ),
  );
  await _tapInput(tester, find.byWidget(keyRow.more!));
  try {
    verify();
  } finally {
    await _leaveTerminal(tester);
  }
}

Future<void> _tapInput(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
}

void _setStatus(_TerminalScenario scene, AgentStatus status) =>
    scene.graphEvent(
      PaneAgentStatusChangedEventData(
        paneId: 'agent',
        workspaceId: _terminalWorkspace,
        agentStatus: status,
        agent: 'claude',
      ),
    );

void _terminalInputScenarios(Brightness theme) {
  testWidgets('fixed key RPCs, drawer memory, and no long press repeat', (
    tester,
  ) async {
    final scene = await _inputScene(tester, theme);
    expect(_drawer, findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    for (final (label, icon) in [
      ('Up', HerdrIconName.arrowUp),
      ('Down', HerdrIconName.arrowDown),
      ('Left', HerdrIconName.arrowLeft),
      ('Right', HerdrIconName.arrowRight),
    ]) {
      expect(tester.widget<HerdrKeyChip>(_keyChip(label)).icon, icon);
    }
    for (final (label, name) in [
      ('Up', 'up'),
      ('Down', 'down'),
      ('Left', 'left'),
      ('Right', 'right'),
      ('ENTER', 'enter'),
      ('ESC', 'esc'),
      ('TAB', 'tab'),
      ('^C', 'ctrl+c'),
    ]) {
      await _tapInput(tester, _keyChip(label));
      expect(scene.inputs.last.request.method, 'pane.send_keys');
      expect(scene.inputs.last.request.params, {
        'pane_id': 'agent',
        'keys': [name],
      });
      expect(scene.inputs.last.expectedGeneration, 1);
    }
    final beforeLongPress = scene.inputs.length;
    await tester.longPress(_keyChip('ENTER'));
    await scene.settle(tester);
    expect(scene.inputs.length, lessThanOrEqualTo(beforeLongPress + 1));
    expect(find.byKey(const ValueKey('terminal-mic-slot')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('terminal-mic-slot'))),
      Size.zero,
    );

    await _tapInput(tester, _keyChip('MORE'));
    await scene.settle(tester);
    expect(_drawer, findsOneWidget);
    await scene.capture(tester, theme, 'TRM-KEYS-DRAWER');
    final drawerLegends = tester
        .widget<HerdrKeyRow>(_drawer)
        .chips
        .map((chip) => chip.label);
    expect(drawerLegends, [
      '⇧TAB',
      '^D',
      '^Z',
      '^L',
      '^R',
      '^A',
      '^E',
      '^U',
      '^W',
      'BKSP',
      'HOME',
      'END',
      'PGUP',
      'PGDN',
      'SPACE',
    ]);
    for (final (label, value, isText) in [
      ('⇧TAB', 'shift+tab', false),
      ('^D', 'ctrl+d', false),
      ('^Z', 'ctrl+z', false),
      ('^L', 'ctrl+l', false),
      ('^R', 'ctrl+r', false),
      ('^A', 'ctrl+a', false),
      ('^E', 'ctrl+e', false),
      ('^U', 'ctrl+u', false),
      ('^W', 'ctrl+w', false),
      ('BKSP', 'backspace', false),
      ('HOME', '\x1b[H', true),
      ('END', '\x1b[F', true),
      ('PGUP', '\x1b[5~', true),
      ('PGDN', '\x1b[6~', true),
      ('SPACE', 'space', false),
    ]) {
      await _tapInput(tester, _keyChip(label));
      expect(
        scene.inputs.last.request.method,
        isText ? 'pane.send_text' : 'pane.send_keys',
      );
      expect(scene.inputs.last.request.params, {
        'pane_id': 'agent',
        if (isText) 'text': value else 'keys': [value],
      });
    }
    final restored = TerminalSettings();
    addTearDown(restored.dispose);
    await tester.pump();
    expect(restored.drawerOpen, isTrue);
    await _tapInput(tester, _keyChip('MORE'));
    expect(_drawer, findsNothing);
    final restoredClosed = TerminalSettings();
    addTearDown(restoredClosed.dispose);
    await tester.pump();
    expect(restoredClosed.drawerOpen, isFalse);
    await _leaveTerminal(tester);
  });

  testWidgets(
    'composer draft memory, whitespace, retry and single submission',
    (tester) async {
      final scene = await _inputScene(tester, theme);
      await tester.enterText(_composer, '   ');
      await tester.pump();
      expect(
        tester
            .widget<TerminalComposerBar>(find.byType(TerminalComposerBar))
            .onSend,
        isNull,
      );
      await tester.testTextInput.receiveAction(TextInputAction.send);
      expect(scene.inputs, isEmpty);
      await tester.enterText(_composer, 'run\nall tests');
      await tester.pump();
      scene.store.setFullscreenPane(null);
      await scene.settle(tester);
      scene.store.openFullscreenPane(_terminalShell);
      await scene.settle(tester);
      expect(tester.widget<TextField>(_composer).controller!.text, isEmpty);
      scene.store.openFullscreenPane(_terminalAgent);
      await scene.settle(tester);
      expect(
        tester.widget<TextField>(_composer).controller!.text,
        'run\nall tests',
      );

      scene.holdInputs = true;
      await tester.tap(_send);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await scene.settle(tester);
      expect(scene.inputs, hasLength(1));
      expect(scene.inputs.single.request.method, 'pane.send_input');
      expect(scene.inputs.single.request.params, {
        'pane_id': 'agent',
        'text': 'run all tests',
        'keys': ['enter'],
      });
      expect(tester.widget<TextField>(_composer).readOnly, isTrue);
      await scene.capture(tester, theme, 'TRM-SENDING');
      scene.finishInput(scene.inputs.single, transportError: _beforeDispatch);
      await scene.settle(tester);
      expect(tester.widget<TextField>(_composer).readOnly, isFalse);
      expect(find.text('NOT SENT'), findsOneWidget);
      expect(find.text('RETRY'), findsOneWidget);
      await scene.capture(tester, theme, 'TRM-NOT-SENT');

      await _tapInput(tester, find.text('RETRY'));
      expect(find.text('NOT SENT'), findsNothing);
      expect(scene.inputs, hasLength(2));
      expect(
        scene.inputs.last.request.params,
        scene.inputs.first.request.params,
      );
      tester.widget<TextField>(_composer).onChanged!('later draft');
      scene.finishInput(scene.inputs.last);
      await scene.settle(tester);
      expect(
        tester.widget<TextField>(_composer).controller!.text,
        'later draft',
      );
      await _tapInput(tester, _send);
      scene.finishInput(scene.inputs.last, rpcError: _hostRejected);
      await scene.settle(tester);
      expect(find.text('MAYBE SENT — CHECK THE OUTPUT'), findsOneWidget);
      expect(find.text('RETRY'), findsNothing);
      expect(
        tester.widget<TextField>(_composer).controller!.text,
        'later draft',
      );
      await scene.capture(tester, theme, 'TRM-MAYBE-SENT');

      await _tapInput(tester, _keyChip('ESC'));
      expect(find.text('MAYBE SENT — CHECK THE OUTPUT'), findsNothing);
      scene.finishInput(scene.inputs.last, transportError: _beforeDispatch);
      await scene.settle(tester);
      expect(find.text('NOT SENT'), findsOneWidget);
      expect(find.text('RETRY'), findsNothing);
      await scene.capture(tester, theme, 'TRM-NOT-SENT-KEY');
      await _leaveTerminal(tester);
    },
  );

  testWidgets('8 waiting keys in order, failed and obsolete queues drop', (
    tester,
  ) async {
    final scene = await _inputScene(tester, theme);
    scene.holdInputs = true;
    const queue = ['Up', 'Down', 'Left', 'Right', 'ENTER', 'ESC', 'TAB', '^C'];
    for (final label in ['TAB', ...queue, 'TAB']) {
      await _tapInput(tester, _keyChip(label));
    }
    expect(scene.inputs, hasLength(1));
    for (var index = 0; index < queue.length; index++) {
      scene.finishInput(scene.inputs.last);
      await tester.pump();
      expect(scene.inputs, hasLength(index + 2));
      final wanted = terminalKeyRow.singleWhere(
        (key) => key.legend == queue[index],
      );
      expect(scene.inputs.last.request.params['keys'], [wanted.name]);
    }
    scene.finishInput(scene.inputs.last);
    await scene.settle(tester);
    expect(scene.inputs, hasLength(9));

    await _tapInput(tester, _keyChip('ESC'));
    await tester.enterText(_composer, 'keep this draft');
    await tester.pump();
    await _tapInput(tester, _send);
    expect(tester.widget<TextField>(_composer).readOnly, isTrue);
    scene.finishInput(scene.inputs.last, transportError: _afterDispatch);
    await scene.settle(tester);
    expect(find.text('MAYBE SENT — CHECK THE OUTPUT'), findsOneWidget);
    expect(tester.widget<TextField>(_composer).readOnly, isFalse);
    expect(
      tester.widget<TextField>(_composer).controller!.text,
      'keep this draft',
    );
    expect(scene.inputs, hasLength(10));

    await _tapInput(tester, _keyChip('ESC'));
    await _tapInput(tester, _send);
    final old = scene.inputs.last;
    expect(old.expectedGeneration, 1);
    scene.harness.emitTransportPhase(
      _terminalHost,
      ConnectionPhase.reconnecting,
    );
    await scene.settle(tester);
    expect(tester.widget<TextField>(_composer).enabled, isFalse);
    expect(_chipEnabled(tester, 'ESC'), isFalse);
    expect(
      tester.widget<TextField>(_composer).controller!.text,
      'keep this draft',
    );
    await scene.harness.syncMachineLive(
      _terminalHost,
      scene.harness.nextSnapshots[_terminalHost]!,
    );
    await scene.settle(tester);
    scene.finishInput(old, transportError: _beforeDispatch);
    await scene.settle(tester);
    expect(scene.inputs, hasLength(11));
    expect(tester.widget<TextField>(_composer).readOnly, isFalse);
    await _tapInput(tester, _send);
    expect(scene.inputs.last.expectedGeneration, 2);
    scene.finishInput(
      scene.inputs.last,
      rpcError: const HerdrRpcError(
        code: 'pane_not_found',
        message: 'Pane closed.',
      ),
    );
    await scene.settle(tester);
    expect(find.byType(TerminalComposerBar), findsNothing);
    expect(find.byType(FeedTombstoneAccordion), findsOneWidget);
    await scene.capture(tester, theme, 'TRM-PANE-CLOSED');
    await _leaveTerminal(tester);
  });

  testWidgets('quick reply refusal, lock transitions, and blocked episode', (
    tester,
  ) async {
    final scene = await _inputScene(tester, theme, blocked: true);
    scene.holdInputs = true;
    await _tapInput(tester, _keyChip('ESC'));
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    await _tapInput(tester, _keyChip(_replyLabel));
    expect(scene.inputs, hasLength(1));
    scene.finishInput(scene.inputs.last);
    await scene.settle(tester);

    scene.refuseReply = true;
    await _tapInput(tester, _keyChip(_replyLabel));
    expect(scene.inputs, hasLength(2));
    expect(find.text('NOT SENT'), findsNothing);
    expect(_chipEnabled(tester, _replyLabel), isTrue);
    scene.refuseReply = false;
    await scene.settle(tester);
    expect(scene.inputs, hasLength(2));

    await _tapInput(tester, _keyChip(_replyLabel));
    expect(scene.inputs.last.tryDispatch, isTrue);
    expect(scene.inputs.last.request.params['keys'], ['1']);
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    scene.finishInput(scene.inputs.last);
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    await scene.capture(tester, theme, 'TRM-REPLY-SENT');

    scene.agentText = _numberedPrompt('run tests', '›');
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    scene.agentText = _numberedPrompt('deploy tests');
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isTrue);
    await _tapInput(tester, _keyChip(_replyLabel));
    scene.finishInput(scene.inputs.last, transportError: _afterDispatch);
    await scene.settle(tester);
    expect(find.text('MAYBE SENT — CHECK THE OUTPUT'), findsOneWidget);

    scene.agentText = _numberedPrompt('unrelated output');
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    _setStatus(scene, AgentStatus.working);
    await scene.settle(tester);
    expect(_replyRow, findsNothing);
    _setStatus(scene, AgentStatus.blocked);
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isTrue);
    await _leaveTerminal(tester);
  });

  testWidgets('a blocked episode waits for a current read', (tester) async {
    final scene = await _inputScene(
      tester,
      theme,
      agentText: _numberedPrompt(),
    );
    expect(_replyRow, findsNothing);
    final initialReadCount = scene.reads.length;
    scene.holdReads = true;
    _setStatus(scene, AgentStatus.blocked);
    await scene.settle(tester);
    expect(scene.reads.length, greaterThan(initialReadCount));
    expect(_replyRow, findsOneWidget);
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    expect(_chipEnabled(tester, '2 Skip'), isFalse);
    scene.holdReads = false;
    scene.complete(scene.reads.last);
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isTrue);
    await _leaveTerminal(tester);
  });

  testWidgets('a draft survives a temporary loss of the machine snapshot', (
    tester,
  ) async {
    final scene = await _inputScene(tester, theme);
    final harness = scene.harness;
    await tester.enterText(_composer, 'keep this draft');
    scene.store.foldPane(_terminalAgent);
    await scene.settle(tester);

    final machine = harness.machineController.machineById(_terminalHost)!;
    await harness.machineController.saveMachine(
      machine.copyWith(host: 'replacement.example'),
    );
    await scene.settle(tester);
    expect(scene.store.stateFor(_terminalHost)!.snapshot, isNull);
    expect(scene.store.closedPaneTombstones, isEmpty);

    await harness.syncMachineLive(
      _terminalHost,
      harness.nextSnapshots[_terminalHost]!,
    );
    scene.store.openFullscreenPane(_terminalAgent);
    await scene.settle(tester);
    expect(
      tester.widget<TextField>(_composer).controller!.text,
      'keep this draft',
    );
    await _leaveTerminal(tester);
  });

  testWidgets('closing a pane evicts its input and a reused ID starts fresh', (
    tester,
  ) async {
    final scene = await _inputScene(tester, theme, blocked: true);
    final input = scene.settings.inputFor(
      _terminalAgent,
      scene.store,
      scene.harness.pool,
    );
    await tester.enterText(_composer, 'old draft');
    await _tapInput(tester, _keyChip(_replyLabel));
    await scene.settle(tester);
    expect(input.draft, 'old draft');
    expect(_chipEnabled(tester, _replyLabel), isFalse);

    scene.store.markPaneClosed(_terminalAgent);
    expect(scene.store.closedPaneTombstones, contains(_terminalAgent));
    expect(() => input.addListener(() {}), throwsFlutterError);
    await scene.settle(tester);
    expect(find.byType(FeedTombstoneAccordion), findsOneWidget);

    final shellInput = scene.settings.inputFor(
      _terminalShell,
      scene.store,
      scene.harness.pool,
    );
    const graphRemoval = PaneClosedEvent(
      paneId: 'shell',
      workspaceId: _terminalWorkspace,
    );
    scene.graphEvent(graphRemoval);
    await scene.settle(tester);
    expect(scene.store.closedPaneTombstones, isNot(contains(_terminalShell)));
    expect(
      scene.store.stateFor(_terminalHost)?.snapshot?.paneById('shell'),
      isNull,
    );
    expect(() => shellInput.addListener(() {}), throwsFlutterError);

    scene.graphEvent(
      const PaneClosedEvent(paneId: 'agent', workspaceId: _terminalWorkspace),
    );
    await scene.settle(tester);
    scene.store.dismissTombstone(_terminalAgent);
    scene.graphEvent(
      PaneCreatedEvent(pane: _terminalAgentPane(AgentStatus.blocked)),
    );
    scene.graphEvent(
      const PaneAgentDetectedEvent(
        paneId: 'agent',
        workspaceId: _terminalWorkspace,
        agent: 'claude',
        finalStatus: AgentStatus.blocked,
      ),
    );
    await scene.settle(tester);
    scene.store.openFullscreenPane(_terminalAgent);
    await scene.settle(tester);
    expect(input.enabled, isFalse);
    expect(tester.widget<TextField>(_composer).controller!.text, isEmpty);
    expect(_chipEnabled(tester, _replyLabel), isTrue);
    await _tapInput(tester, _keyChip(_replyLabel));
    expect(scene.inputs, hasLength(2));
    await _leaveTerminal(tester);
  });

  testWidgets('a change to the last wrapped choice refuses a stale tap', (
    tester,
  ) async {
    final scene = await _inputScene(
      tester,
      theme,
      blocked: true,
      agentText: _numberedPrompt('run tests', '❯', 'old detail'),
    );
    final staleChip = tester.widget<HerdrKeyChip>(
      _keyChip('2 Skip old detail'),
    );
    final region = _terminalSelection(tester).selectableRegion;
    region.selectAll();
    await tester.pump();
    expect(_selectedTerminalText(tester), isNotNull);
    scene.agentText = _numberedPrompt('run tests', '❯', 'new detail');
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_chipEnabled(tester, '2 Skip old detail'), isFalse);
    staleChip.onPressed!();
    await tester.pump();
    expect(scene.inputs, isEmpty);

    region.clearSelection();
    await tester.pump();
    expect(_chipEnabled(tester, '2 Skip new detail'), isTrue);
    await _leaveTerminal(tester);
  });

  testWidgets('selection and RAW reject an older prompt', (tester) async {
    final scene = await _inputScene(tester, theme, blocked: true);
    final region = _terminalSelection(tester).selectableRegion;
    region.selectAll();
    await tester.pump();
    expect(_selectedTerminalText(tester), isNotNull);
    scene.agentText = '${_numberedPrompt()}\nContinue? (y/n)';
    scene.scrollChanged();
    await scene.settle(tester);
    await _tapInput(tester, _keyChip(_replyLabel));
    expect(scene.inputs, isEmpty);
    scene.agentText = _numberedPrompt('new command');
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_shownTerminal(tester).text, contains('run tests'));
    await _tapInput(tester, _keyChip(_replyLabel));
    expect(scene.inputs, isEmpty);
    region.clearSelection();
    await tester.pump();
    expect(_shownTerminal(tester).text, contains('new command'));

    scene.agentVisibleText = _numberedPrompt('older command');
    await _tapInput(tester, _terminalRawCell);
    await scene.settle(tester);
    expect(_replyRow, findsNothing);
    expect(
      scene.reads.any(
        (read) =>
            read.source == ReadSource.recentUnwrapped &&
            read.lines == 40 &&
            read.format == ReadFormat.ansi,
      ),
      isTrue,
    );
    scene.agentVisibleText = scene.agentText;
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isTrue);
    await _tapInput(tester, _keyChip(_replyLabel));
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    scene.agentVisibleText = _numberedPrompt('older command');
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_replyRow, findsNothing);
    scene.agentVisibleText = scene.agentText;
    scene.scrollChanged();
    await scene.settle(tester);
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    await _leaveTerminal(tester);
  });

  testWidgets('inline not sent stays above replies and after they hide', (
    tester,
  ) async {
    final scene = await _inputScene(tester, theme, blocked: true, inline: true);
    expect(find.byType(TerminalComposerBar), findsNothing);
    scene.holdInputs = true;
    scene.holdAdmission = true;
    await _tapInput(tester, _keyChip(_replyLabel));
    expect(_chipEnabled(tester, _replyLabel), isFalse);
    expect(_chipEnabled(tester, '2 Skip'), isFalse);
    scene.finishInput(scene.inputs.single, transportError: _beforeDispatch);
    await scene.settle(tester);
    expect(find.text('NOT SENT'), findsOneWidget);
    expect(find.text('RETRY'), findsNothing);
    expect(_chipEnabled(tester, _replyLabel), isTrue);
    expect(
      tester.getBottomLeft(find.byType(TerminalViewport)).dy,
      lessThan(tester.getTopLeft(find.text('NOT SENT')).dy),
    );
    expect(
      tester.getBottomLeft(find.text('NOT SENT')).dy,
      lessThan(tester.getTopLeft(_replyRow).dy),
    );
    await scene.capture(tester, theme, 'TRM-INLINE-NOT-SENT');

    _setStatus(scene, AgentStatus.working);
    await scene.settle(tester);
    expect(_replyRow, findsNothing);
    expect(find.text('NOT SENT'), findsOneWidget);
    scene.store.foldPane(_terminalAgent);
    await scene.settle(tester);
    scene.store.expandPane(_terminalAgent);
    await scene.settle(tester);
    expect(find.text('NOT SENT'), findsNothing);
    await _leaveTerminal(tester);
  });

  for (final (size, inset, state) in [
    (const Size(360, 640), 220.0, 'TRM-KEYBOARD'),
    (shot.landscape, 144.0, 'TRM-LAND-KEYBOARD'),
  ]) {
    testWidgets('$state shrinks the terminal for the keyboard', (tester) async {
      final scene = await _inputScene(tester, theme, size: size);
      final landscape = size == shot.landscape;
      final height = tester.getSize(find.byType(TerminalViewport)).height;
      if (landscape) {
        expect(find.byType(TerminalComposerBar), findsOneWidget);
        await _tapInput(tester, _keyChip('MORE'));
        expect(_drawer, findsOneWidget);
      } else {
        expect(find.byType(FeedAgentSwitcher), findsOneWidget);
      }
      await tester.enterText(_composer, 'run the tests');
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      addTearDown(tester.view.resetViewInsets);
      await scene.settle(tester);
      expect(find.byType(FeedAgentSwitcher), findsNothing);
      expect(
        tester.getSize(find.byType(TerminalViewport)).height,
        lessThan(height),
      );
      expect(
        tester.getBottomLeft(find.byType(TerminalComposerBar)).dy,
        lessThanOrEqualTo(size.height - inset),
      );
      expect(tester.widget<TextField>(_composer).maxLines, landscape ? 2 : 4);
      expect(_drawer, findsNothing);
      await scene.capture(tester, theme, state);
      if (landscape) {
        expect(_chipEnabled(tester, 'MORE'), isTrue);
        final preferences = await SharedPreferences.getInstance();
        expect(preferences.getBool('terminalKeyDrawerOpen'), isTrue);
        await _tapInput(tester, _keyChip('MORE'));
        expect(_drawer, findsNothing);
        expect(scene.settings.drawerOpen, isTrue);
        expect(preferences.getBool('terminalKeyDrawerOpen'), isTrue);
      }
      final oneLine = tester.getSize(_composer).height;
      await tester.enterText(_composer, 'one\ntwo\nthree\nfour');
      await scene.settle(tester);
      final capped = tester.getSize(_composer).height;
      expect(capped, greaterThan(oneLine));
      await tester.enterText(_composer, 'one\ntwo\nthree\nfour\nfive');
      await scene.settle(tester);
      expect(tester.getSize(_composer).height, capped);
      tester.view.resetViewInsets();
      await scene.settle(tester);
      expect(_drawer, landscape ? findsOneWidget : findsNothing);
      await _leaveTerminal(tester);
    });
  }
}
