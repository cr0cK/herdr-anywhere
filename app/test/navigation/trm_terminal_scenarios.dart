part of 'feed_shell_screen_test.dart';

const _terminalHost = '42ac6000-0000-4000-8000-000000000001';
const _terminalAgent = PaneKey(_terminalHost, 'agent');
const _terminalShell = PaneKey(_terminalHost, 'shell');
const _terminalTab = 'tab';
const _terminalWorkspace = 'workspace';
const _terminalFrame =
    '────────────────────────────────────────────────────────────────────────';
const _terminalPrompt = '\x1b[33m›\x1b[0m run the navigation test suite';
const _terminalScroll = PaneScrollInfo(
  offsetFromBottom: 4,
  maxOffsetFromBottom: 40,
  viewportRows: 10,
);
final _terminalRawCell = find.byWidgetPredicate(
  (widget) => widget is HerdrTopBarIconCell && widget.icon == HerdrIconName.raw,
);

PaneInfo _terminalAgentPane(
  AgentStatus status, {
  String id = 'agent',
  int revision = 418,
}) => _pane(
  id: id,
  wsId: _terminalWorkspace,
  tabId: _terminalTab,
  label: 'Navigation review',
  status: status,
  revision: revision,
  cwd: '/home/user/dev/herdr-anywhere',
);

String _trmAgentText([String prompt = _terminalPrompt, int history = 0]) => [
  for (var index = 0; index < history; index++)
    '  test navigation::step_$index ... \x1b[32mok\x1b[0m',
  '╭$_terminalFrame╮',
  '│ \x1b[33m✻\x1b[0m \x1b[1mClaude Code\x1b[0m',
  '│  cwd: /home/user/dev/herdr-anywhere',
  '╰$_terminalFrame╯',
  '',
  prompt,
  '',
  '\x1b[32m●\x1b[0m I will verify the visible panes before changing the layout.',
  '  ⎿ Running the transport and navigation suites',
  '     test connect_ok ... \x1b[32mok\x1b[0m',
  '     test reconnect_flushes_pending ... \x1b[31mFAILED\x1b[0m',
].join('\n');

String _trmShellText() => [
  for (var index = 1; index <= 8; index++)
    (' \x1b[32m$index\x1b[0m [|||||||||                        12.4%] '
        '  \x1b[36m$index\x1b[0m [|||                                4.1%]'),
  '',
  '\x1b[30;42m    PID USER       CPU% MEM%    TIME+ Command                               \x1b[0m',
  for (var index = 0; index < 12; index++)
    '   41$index  user       0.1  0.8  00:01.20 /usr/bin/test-worker --queue viewport-$index',
].join('\n');

final class _TerminalScenario {
  _TerminalScenario({
    this.status = AgentStatus.working,
    String? agentText,
    this.secondHost,
  }) : agentText = agentText ?? _trmAgentText() {
    harness = _FeedTestHarness(
      machines: [
        MachineProfile(
          id: _terminalHost,
          name: 'dev-host',
          host: 'dev-host.example',
          port: 22,
          username: 'user',
          autoConnect: false,
          createdAt: DateTime.utc(2026, 11, 24),
        ),
        ?secondHost,
      ],
    );
    coordinator = PaneStreamCoordinator(
      sessionStore: harness.sessionStore,
      transportPool: harness.pool,
    );
    settings.attach(harness.sessionStore);
    final fallback = harness.gateway.onCommand;
    harness.gateway.onCommand = (command, gateway) {
      switch (command) {
        case OpenPaneSubscription():
          streams.add(command);
          gateway.emit(
            PaneSubscriptionOpenResult(
              callId: command.callId,
              machineId: command.machineId,
              connectionGeneration: command.expectedConnectionGeneration ?? 1,
              streamGeneration: command.streamGeneration,
            ),
          );
          if (autoAck) {
            unawaited(Future<void>.delayed(Duration.zero, () => ack(command)));
          }
        case SendRpc() when command.request.method.startsWith('pane.send_'):
          inputs.add(command);
          if (command.tryDispatch && refuseReply) {
            finishInput(command, capacityRefused: true);
          } else {
            if (command.tryDispatch && !holdAdmission) {
              gateway.emit(RpcDispatched(callId: command.callId));
            }
            if (!holdInputs) finishInput(command);
          }
        case ReadPaneOutput():
          reads.add(command);
          if (!holdReads) complete(command);
        default:
          fallback?.call(command, gateway);
      }
    };
  }

  final AgentStatus status;
  final MachineProfile? secondHost;
  late final _FeedTestHarness harness;
  late final PaneStreamCoordinator coordinator;
  final settings = TerminalSettings();
  final reads = <ReadPaneOutput>[];
  final inputs = <SendRpc>[];
  bool holdInputs = false;
  bool holdAdmission = false;
  bool refuseReply = false;
  String? agentVisibleText;
  final parsedTexts = <String>[];
  final streams = <OpenPaneSubscription>[];
  final root = GlobalKey();
  String agentText;
  bool holdReads = false;
  bool truncated = false;
  bool autoAck = true;
  SessionStoreController get store => harness.sessionStore;

  Future<void> start() async {
    addTearDown(harness.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(settings.dispose);
    await harness.initialize();
    final snapshot = SessionSnapshot(
      protocol: 22,
      version: '0.9.0',
      workspaces: [
        _ws(
          id: _terminalWorkspace,
          number: 1,
          label: 'api',
          activeTabId: _terminalTab,
          status: status,
          paneCount: 3,
        ),
      ],
      tabs: [
        _tab(
          id: _terminalTab,
          wsId: _terminalWorkspace,
          number: 1,
          label: 'Terminal',
          paneCount: 3,
        ),
      ],
      panes: [
        _terminalAgentPane(status),
        _pane(
          id: 'shell',
          wsId: _terminalWorkspace,
          tabId: _terminalTab,
          label: 'Shell',
        ),
        _pane(
          id: 'other',
          wsId: _terminalWorkspace,
          tabId: _terminalTab,
          label: 'Logs',
        ),
      ],
      agents: [
        _agent(
          paneId: 'agent',
          wsId: _terminalWorkspace,
          tabId: _terminalTab,
          name: 'claude',
          status: status,
        ),
      ],
      layouts: const [],
      focusedWorkspaceId: _terminalWorkspace,
      focusedTabId: _terminalTab,
      focusedPaneId: 'agent',
    );
    await harness.syncMachineLive(_terminalHost, snapshot);
    if (secondHost case final host?) {
      await harness.syncMachineLive(host.id, snapshot);
    }
  }

  Future<void> show(
    WidgetTester tester,
    Brightness theme, {
    Size size = shot.portrait,
  }) async {
    await _setViewport(tester, size);
    await tester.pumpWidget(
      RepaintBoundary(
        key: root,
        child: shot.themed(
          theme,
          FeedShellScreen(
            sessionStore: store,
            machineController: harness.machineController,
            paneStreamCoordinator: coordinator,
            paneBodyHandlesGestures: true,
            paneBodyBuilder: (context, args) => PaneTerminal(
              args: args,
              settings: settings,
              parser: (text) async {
                parsedTexts.add(text);
                if (text == 'malformed fixture') throw const FormatException();
                return parseAnsi(text);
              },
            ),
            terminalHeaderActionsBuilder: (context, args) => [
              if (!args.isMultiOpen)
                PaneTerminalModeCell(args: args, settings: settings),
            ],
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pumpAndSettle();
  }

  Future<void> openLiveTerminal(WidgetTester tester, Brightness theme) async {
    autoAck = false;
    await start();
    store.openFullscreenPane(_terminalAgent);
    await show(tester, theme);
    expect(reads, hasLength(1));
    ack(streams.single);
    await settle(tester);
    expect(reads, hasLength(2));
  }

  Future<void> capture(WidgetTester tester, Brightness theme, String state) =>
      expectLater(
        find.byKey(root),
        matchesGoldenFile(
          '../terminal/goldens/mockups/$state-${theme.name}.png',
        ),
      );

  void complete(ReadPaneOutput command, {String? text, HerdrRpcError? error}) {
    harness.gateway.emit(
      PaneReadResponse(
        callId: command.callId,
        machineId: command.machineId,
        rpcError: error,
        result: error != null
            ? null
            : PaneReadResult(
                paneId: command.paneId,
                workspaceId: _terminalWorkspace,
                tabId: _terminalTab,
                source: command.source,
                format: command.format,
                text:
                    text ??
                    (command.paneId == 'shell'
                        ? _trmShellText()
                        : command.source == ReadSource.visible
                        ? agentVisibleText ?? agentText
                        : agentText),
                revision: 0,
                truncated: truncated,
              ),
      ),
    );
  }

  void finishInput(
    SendRpc command, {
    bool capacityRefused = false,
    HerdrRpcError? rpcError,
    HerdrTransportError? transportError,
  }) {
    harness.gateway.emit(
      RpcResponse(
        callId: command.callId,
        machineId: command.machineId,
        capacityRefused: capacityRefused,
        rpcError: rpcError,
        transportError: transportError,
        success: capacityRefused || rpcError != null || transportError != null
            ? null
            : HerdrSuccessResponse(
                id: command.request.id,
                result: {'type': 'sent'},
              ),
      ),
    );
  }

  void ack(OpenPaneSubscription command) {
    harness.gateway.emit(
      PaneSubscriptionEventNotification(
        PaneSubscriptionStarted(
          machineId: _terminalHost,
          connectionGeneration: command.expectedConnectionGeneration ?? 1,
          streamGeneration: command.streamGeneration,
        ),
      ),
    );
  }

  void targeted(SubscriptionEventKind event, SubscriptionEventData data) {
    final stream = streams.last;
    harness.gateway.emit(
      PaneSubscriptionEventNotification(
        PaneSubscriptionData(
          machineId: _terminalHost,
          connectionGeneration: stream.expectedConnectionGeneration ?? 1,
          streamGeneration: stream.streamGeneration,
          envelope: SubscriptionEventEnvelope(event: event, data: data),
        ),
      ),
    );
  }

  void scrollChanged() => targeted(
    SubscriptionEventKind.paneScrollChanged,
    const PaneScrollChangedEvent(
      paneId: 'agent',
      workspaceId: _terminalWorkspace,
      scroll: _terminalScroll,
    ),
  );

  void statusChanged() => targeted(
    SubscriptionEventKind.paneAgentStatusChanged,
    PaneAgentStatusChangedSubscriptionEvent(
      paneId: 'agent',
      workspaceId: _terminalWorkspace,
      agentStatus: AgentStatus.blocked,
    ),
  );

  void graphEvent(EventData event) {
    harness.gateway.emit(
      EventReceived(
        machineId: _terminalHost,
        connectionGeneration: store
            .stateFor(_terminalHost)!
            .connectionGeneration,
        envelope: EventEnvelope(event: event.kind, data: event),
      ),
    );
  }
}

TerminalDocument _shownTerminal(WidgetTester tester) =>
    tester.widget<TerminalViewport>(find.byType(TerminalViewport)).document!;

SelectionAreaState _terminalSelection(WidgetTester tester) =>
    tester.state<SelectionAreaState>(find.byType(SelectionArea));

String? _selectedTerminalText(WidgetTester tester) => tester
    .widget<SelectionContainer>(
      find
          .descendant(
            of: find.byType(SelectionArea),
            matching: find.byType(SelectionContainer),
          )
          .first,
    )
    .delegate
    ?.getSelectedContent()
    ?.plainText;

ScrollPosition _terminalVertical(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(TerminalViewport),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable && widget.axisDirection == AxisDirection.up,
        ),
      ),
    )
    .position;

Future<void> _leaveTerminal(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void terminalScenarios() {
  for (final theme in Brightness.values) {
    group('TRM ${theme.name}', () {
      setUpAll(shot.loadFonts);
      _terminalInputScenarios(theme);

      testWidgets('agent and shell defaults, per-pane mode and inline chrome', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.start();
        scene.store.openFullscreenPane(_terminalAgent);
        await scene.show(tester, theme);
        expect(_shownTerminal(tester).mode, TerminalMode.readable);
        expect(_shownTerminal(tester).revision, 418);
        expect(find.text('· LIVE'), findsOneWidget);
        expect(scene.reads.last.lines, 400);
        await scene.capture(tester, theme, 'TRM-FULL-AGENT');

        await tester.tap(_terminalRawCell);
        await scene.settle(tester);
        expect(_shownTerminal(tester).mode, TerminalMode.raw);
        expect(scene.reads.last.source, ReadSource.visible);
        expect(scene.reads.last.lines, isNull);
        expect(
          tester.widget<HerdrTopBarIconCell>(_terminalRawCell).selected,
          isTrue,
        );
        await scene.capture(tester, theme, 'TRM-FULL-AGENT-RAW');

        await tester.tap(find.byType(HerdrBackButton));
        await scene.settle(tester);
        scene.store.expandPane(_terminalAgent);
        await scene.settle(tester);
        expect(_shownTerminal(tester).mode, TerminalMode.raw);
        expect(_terminalRawCell, findsNothing);
        expect(find.text('· LIVE'), findsNothing);
        expect(
          tester.getSize(find.byType(TerminalViewport)).height,
          lessThanOrEqualTo(220),
        );

        scene.store.openFullscreenPane(_terminalAgent);
        await scene.settle(tester);
        expect(_shownTerminal(tester).mode, TerminalMode.raw);
        final beforeRevision = scene.reads.length;
        scene.graphEvent(
          PaneUpdatedEvent(
            pane: _terminalAgentPane(AgentStatus.working, revision: 419),
          ),
        );
        await scene.settle(tester);
        expect(scene.reads.length, beforeRevision + 1);
        await tester.enterText(_composer, 'move this draft');
        await tester.pump();
        scene.graphEvent(
          PaneMovedEvent(
            previousPaneId: 'agent',
            previousWorkspaceId: _terminalWorkspace,
            previousTabId: _terminalTab,
            pane: _terminalAgentPane(
              AgentStatus.working,
              id: 'moved',
              revision: 420,
            ),
          ),
        );
        await scene.settle(tester);
        const moved = PaneKey(_terminalHost, 'moved');
        expect(scene.store.fullscreenPaneKey, moved);
        expect(scene.reads.last.paneId, moved.paneId);
        expect(_shownTerminal(tester).mode, TerminalMode.raw);
        expect(
          tester.widget<TextField>(_composer).controller!.text,
          'move this draft',
        );
        expect(_shownTerminal(tester).revision, 420);
        await tester.tap(find.byType(HerdrBackButton));
        await scene.settle(tester);
        scene.store.setEntityView(FeedEntityView.shells);
        scene.store.openFullscreenPane(_terminalShell);
        await scene.settle(tester);
        expect(_shownTerminal(tester).mode, TerminalMode.raw);
        await scene.capture(tester, theme, 'TRM-FULL-SHELL-RAW');

        await tester.tap(_terminalRawCell);
        await scene.settle(tester);
        expect(_shownTerminal(tester).mode, TerminalMode.readable);
        expect(scene.settings.modeFor(moved, agent: true), TerminalMode.raw);
        await _leaveTerminal(tester);
      });

      testWidgets('400 to 1000 once, retaining same text, and stale output', (
        tester,
      ) async {
        final scene = _TerminalScenario(
          agentText: _trmAgentText(_terminalPrompt, 80),
        )..truncated = true;
        await scene.start();
        scene.store.openFullscreenPane(_terminalAgent);
        await scene.show(tester, theme);
        final body = find.byType(TerminalViewport);
        final scroll = _terminalVertical(tester);
        await tester.drag(body, const Offset(0, 110));
        await scene.settle(tester);
        expect(find.byType(TerminalTailChip), findsOneWidget);
        await scene.capture(tester, theme, 'TRM-TAIL');

        final beforeSend = scene.reads.length;
        await _tapInput(tester, _keyChip('ENTER'));
        expect(scene.reads.length, beforeSend + 1);
        await scene.settle(tester);
        expect(scroll.pixels, 0);
        expect(find.byType(TerminalTailChip), findsNothing);

        final before = scene.reads.length;
        scroll.jumpTo(scroll.maxScrollExtent - 22);
        await tester.pumpAndSettle();
        await tester.drag(body, const Offset(0, 110));
        await tester.pumpAndSettle();
        expect(_shownTerminal(tester).depth, 1000);
        expect(scene.reads.skip(before).map((cmd) => cmd.lines), [1000]);
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.text(terminalHistoryLimitLabel), findsOneWidget);
        await scene.capture(tester, theme, 'TRM-FULL-HISTORY');
        await tester.drag(body, const Offset(0, 100));
        await tester.pumpAndSettle();
        expect(scene.reads.skip(before).map((cmd) => cmd.lines), [1000]);

        await tester.enterText(_composer, 'keep this draft');
        await tester.pump();
        scene.harness.holdSnapshotMachines.add(_terminalHost);
        unawaited(scene.store.resyncMachine(_terminalHost));
        await scene.settle(tester);
        expect(find.text('· SYNCING…'), findsOneWidget);
        expect(_shownTerminal(tester).text, scene.agentText);
        scene.harness.holdSnapshotMachines.remove(_terminalHost);
        scene.harness.emitTransportPhase(
          _terminalHost,
          ConnectionPhase.reconnecting,
        );
        await scene.settle(tester);
        expect(_shownTerminal(tester).text, scene.agentText);
        expect(find.text('· STALE'), findsOneWidget);
        await tester.tap(find.text('BOTTOM'));
        await scene.settle(tester);
        expect(
          tester.widget<TextField>(_composer).controller!.text,
          'keep this draft',
        );
        await scene.capture(tester, theme, 'TRM-OFFLINE');
        await tester.pump(const Duration(seconds: 3));
        expect(scene.reads.skip(before).map((cmd) => cmd.lines), [1000]);
        await _leaveTerminal(tester);
      });

      testWidgets('history growth without overlap keeps distance from tail', (
        tester,
      ) async {
        final scene = _TerminalScenario(
          agentText: _trmAgentText(_terminalPrompt, 80),
        );
        await scene.openLiveTerminal(tester, theme);
        final scroll = _terminalVertical(tester);
        final oldExtent = scroll.maxScrollExtent;
        scroll.jumpTo(oldExtent - 22);
        await tester.pumpAndSettle();
        scene.holdReads = true;
        await tester.drag(find.byType(TerminalViewport), const Offset(0, 110));
        await tester.pumpAndSettle();
        expect(scene.reads.map((command) => command.lines), [400, 400, 1000]);
        final distanceFromTail = scroll.pixels;
        expect(distanceFromTail, greaterThan(0));
        final replacement = List.generate(
          160,
          (i) => 'BUILD OUTPUT $i',
        ).join('\n');
        scene.complete(scene.reads.last, text: replacement);
        await scene.settle(tester);
        expect(_shownTerminal(tester).depth, 1000);
        expect(_shownTerminal(tester).text, replacement);
        expect(scroll.maxScrollExtent, greaterThan(oldExtent));
        expect(scroll.pixels, closeTo(distanceFromTail, 0.1));
        expect(scene.reads, hasLength(3));
        await _leaveTerminal(tester);
      });

      testWidgets('blocked connection retains cached output and stale chrome', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        final cached = _shownTerminal(tester);
        scene.harness.emitTransportPhase(
          _terminalHost,
          ConnectionPhase.error,
          error: const HerdrTransportError(
            kind: HerdrTransportErrorKind.knownHostStoreCorrupt,
            message: 'Known-host storage is blocked',
            isRetryable: false,
          ),
        );
        await scene.settle(tester);
        expect(scene.store.fullscreenPaneKey, _terminalAgent);
        expect(_shownTerminal(tester), same(cached));
        expect(find.text('· STALE'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        expect(scene.reads, hasLength(2));
        await _leaveTerminal(tester);
      });

      testWidgets('removing a stale host dismisses the terminal route', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        scene.harness.emitTransportPhase(
          _terminalHost,
          ConnectionPhase.reconnecting,
        );
        await scene.settle(tester);
        final route = ModalRoute.of(
          tester.element(find.byType(TerminalViewport)),
        )!;
        expect(route.settings.name, '/feed/terminal/singleColumn');
        expect(find.text('· STALE'), findsOneWidget);
        await scene.harness.machineController.deleteMachine(_terminalHost);
        await scene.settle(tester);
        expect(route.isActive, isFalse);
        expect(scene.store.fullscreenPaneKey, isNull);
        expect(find.byType(TerminalViewport), findsNothing);
        expect(scene.reads, hasLength(2));
        await _leaveTerminal(tester);
      });

      testWidgets(
        'forgetting the wide terminal host returns to the split view',
        (tester) async {
          const secondHostId = '42ac6000-0000-4000-8000-000000000002';
          final scene = _TerminalScenario(
            secondHost: MachineProfile(
              id: secondHostId,
              name: 'other-host',
              host: 'other-host.example',
              port: 22,
              username: 'user',
              autoConnect: false,
              createdAt: DateTime.utc(2026, 11, 24),
            ),
          );
          await scene.start();
          scene.store.setFocusedDetailPane(_terminalAgent);
          await scene.show(tester, theme, size: shot.landscape);
          final expand = find.bySemanticsLabel('Expand terminal full width');
          await tester.tap(expand);
          await scene.settle(tester);
          final route = ModalRoute.of(
            tester.element(find.byType(TerminalViewport)),
          )!;
          expect(route.settings.name, '/feed/terminal/landscapeSplit');
          scene.harness.emitTransportPhase(
            _terminalHost,
            ConnectionPhase.reconnecting,
          );
          await scene.settle(tester);
          expect(route.isActive, isTrue);
          expect(find.text('· STALE'), findsOneWidget);
          await scene.harness.machineController.deleteMachine(_terminalHost);
          await scene.settle(tester);
          expect(route.isActive, isFalse);
          expect(expand, findsOneWidget);
          expect(
            scene.store.focusedDetailPaneKey,
            const PaneKey(secondHostId, 'agent'),
          );
          await _leaveTerminal(tester);
        },
      );

      testWidgets('prompt replies and wide mockup states', (tester) async {
        final scene = _TerminalScenario(status: AgentStatus.blocked);
        await scene.start();
        scene.store.openFullscreenPane(_terminalAgent);
        await scene.show(tester, theme);
        for (final (state, prompt) in [
          (
            'TRM-FULL-BLOCKED',
            'Choose a verification step:\n  1. Run all\n  2. Run targeted\n  3. Skip',
          ),
          ('TRM-FULL-YN', 'Continue with the migration? (y/n)'),
          (
            'TRM-FULL-BLOCKED-OTHER',
            'Enter a destination for the diagnostic report:',
          ),
        ]) {
          scene.agentText = _trmAgentText(prompt);
          await tester.pump(const Duration(seconds: 2));
          await scene.settle(tester);
          expect(_shownTerminal(tester).text, contains(prompt));
          expect(
            _replyRow,
            state == 'TRM-FULL-BLOCKED' ? findsOneWidget : findsNothing,
          );
          await scene.capture(tester, theme, state);
        }
        await tester.tap(find.byType(HerdrBackButton));
        await scene.settle(tester);
        scene.store.expandPane(_terminalAgent);
        await scene.settle(tester);
        await scene.capture(tester, theme, 'TRM-INLINE-FALLBACK');

        scene.agentText = _trmAgentText(
          'Choose an action:\n  1. Review\n  2. Continue',
        );
        await tester.pump(const Duration(seconds: 2));
        await scene.settle(tester);
        expect(_shownTerminal(tester).text, contains('Choose an action'));
        await scene.capture(tester, theme, 'TRM-INLINE-BLOCKED');

        scene.store.foldPane(_terminalAgent);
        scene.store.setFocusedDetailPane(_terminalAgent);
        await scene.show(tester, theme, size: shot.landscape);
        expect(_terminalRawCell, findsOneWidget);
        await scene.capture(tester, theme, 'TRM-LAND-SPLIT');

        scene.store.setEntityView(FeedEntityView.shells);
        scene.store.setFocusedDetailPane(_terminalShell);
        await scene.settle(tester);
        await tester.tap(find.bySemanticsLabel('Expand terminal full width'));
        await scene.settle(tester);
        expect(_shownTerminal(tester).mode, TerminalMode.raw);
        await scene.capture(tester, theme, 'TRM-LAND-FULL');
        await _leaveTerminal(tester);
      });

      testWidgets('tablet dual panes and independent RAW controls', (
        tester,
      ) async {
        final scene = _TerminalScenario(status: AgentStatus.blocked);
        await scene.start();
        scene.store.setFocusedDetailPane(_terminalAgent);
        await scene.show(tester, theme, size: shot.tablet);
        await tester.tap(find.text('SPLIT 2'));
        await scene.settle(tester);
        expect(_terminalRawCell, findsNWidgets(2));
        expect(
          tester
              .widgetList<TerminalViewport>(find.byType(TerminalViewport))
              .map((body) => body.document?.mode)
              .toSet(),
          TerminalMode.values.toSet(),
        );
        expect(find.byType(TerminalComposerBar), findsNWidgets(2));
        final composers = find.byType(TerminalComposerBar);
        for (var index = 0; index < 2; index++) {
          final field = find.descendant(
            of: composers.at(index),
            matching: find.byType(TextField),
          );
          await tester.enterText(field, 'pane ${index + 1}');
          await tester.pump();
          await tester.tap(
            find.descendant(
              of: composers.at(index),
              matching: find.text('SEND'),
            ),
          );
          await scene.settle(tester);
        }
        expect(
          scene.inputs.map((input) => input.request.params['pane_id']).toSet(),
          hasLength(2),
        );
        await scene.capture(tester, theme, 'TRM-TAB-DUAL');
        await tester.tap(_terminalRawCell.first);
        await scene.settle(tester);
        expect(
          tester
              .widgetList<TerminalViewport>(find.byType(TerminalViewport))
              .map((body) => body.document?.mode),
          everyElement(TerminalMode.raw),
        );
        await _leaveTerminal(tester);
      });

      testWidgets(
        'stream retry, parse and read errors, and pane-closed route',
        (tester) async {
          final scene = _TerminalScenario();
          await scene.start();
          scene.store.openFullscreenPane(_terminalAgent);
          await scene.show(tester, theme);
          final previous = _shownTerminal(tester);
          scene.holdReads = true;
          await tester.pump(const Duration(seconds: 2));
          scene.complete(scene.reads.last, text: 'malformed fixture');
          await scene.settle(tester);
          expect(find.byType(FeedPaneReadBanner), findsOneWidget);
          expect(_shownTerminal(tester), same(previous));

          await tester.pump(const Duration(seconds: 2));
          scene.complete(
            scene.reads.last,
            error: const HerdrRpcError(code: 'busy', message: 'read busy'),
          );
          await scene.settle(tester);
          final beforeRetry = scene.reads.length;
          expect(find.text('STALE · RETRY'), findsOneWidget);
          await tester.tap(find.text('RETRY'));
          await tester.pump();
          expect(scene.reads.length, beforeRetry + 1);
          scene.complete(scene.reads.last);
          await scene.settle(tester);
          expect(find.byType(FeedPaneReadBanner), findsNothing);
          expect(_shownTerminal(tester).lines, same(previous.lines));

          final failed = scene.streams.last;
          scene.autoAck = false;
          scene.harness.gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionError(
                machineId: _terminalHost,
                connectionGeneration: failed.expectedConnectionGeneration ?? 1,
                streamGeneration: failed.streamGeneration,
                error: const HerdrRpcError(
                  code: 'busy',
                  message: 'stream busy',
                ),
              ),
            ),
          );
          await scene.settle(tester);
          final beforeAck = scene.reads.length;
          await tester.tap(find.text('· STREAM DEGRADED'));
          await scene.settle(tester);
          expect(
            scene.streams.last.streamGeneration,
            isNot(failed.streamGeneration),
          );
          expect(scene.reads.length, beforeAck);
          scene.ack(scene.streams.last);
          await scene.settle(tester);
          expect(scene.reads.length, beforeAck + 1);
          scene.complete(
            scene.reads.last,
            error: const HerdrRpcError(code: 'pane_not_found', message: 'gone'),
          );
          await scene.settle(tester);
          expect(find.byType(TerminalViewport), findsNothing);
          expect(find.byType(FeedTombstoneAccordion), findsOneWidget);
          await _leaveTerminal(tester);
        },
      );

      testWidgets('ANSI single-flight isolates plain preview and queues once', (
        tester,
      ) async {
        final scene = _TerminalScenario()
          ..autoAck = false
          ..holdReads = true;
        await scene.start();
        scene.store.openFullscreenPane(_terminalAgent);
        final plain = scene.coordinator.runSingleFlightRead(
          _terminalAgent,
          () => scene.harness.pool.readPaneOutput(
            _terminalHost,
            paneId: 'agent',
            lines: 20,
          ),
        );
        await scene.show(tester, theme);
        expect(scene.reads.map((command) => command.format), [
          ReadFormat.text,
          ReadFormat.ansi,
        ]);
        scene.complete(scene.reads.first, text: 'plain preview');
        expect((await plain).text, 'plain preview');
        scene.ack(scene.streams.single);
        await scene.settle(tester);
        scene.scrollChanged();
        scene.scrollChanged();
        await tester.pump(const Duration(milliseconds: 150));
        expect(scene.reads, hasLength(2));
        scene.complete(scene.reads.last);
        await scene.settle(tester);
        expect(scene.reads, hasLength(3));
        expect(scene.reads.last.format, ReadFormat.ansi);
        expect(_shownTerminal(tester).text, scene.agentText);
        scene.complete(scene.reads.last);
        await scene.settle(tester);
        expect(scene.reads, hasLength(3));
        await _leaveTerminal(tester);
      });

      testWidgets('scroll and status events coalesce at 100 ms', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        scene.scrollChanged();
        scene.statusChanged();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 99));
        expect(scene.reads, hasLength(2));
        await tester.pump(const Duration(milliseconds: 1));
        expect(scene.reads, hasLength(3));
        await scene.settle(tester);
        expect(scene.reads, hasLength(3));
        await _leaveTerminal(tester);
      });

      testWidgets('selection holds the newest read until it is cleared', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        final cached = _shownTerminal(tester);
        final region = _terminalSelection(tester).selectableRegion;
        region.selectAll();
        await tester.pump();
        expect(_selectedTerminalText(tester), isNotNull);
        for (final (count, text) in [
          (3, 'first selection update'),
          (4, 'latest selection update'),
        ]) {
          scene.agentText = text;
          scene.scrollChanged();
          await scene.settle(tester);
          expect(scene.reads, hasLength(count));
          expect(_shownTerminal(tester), same(cached));
        }
        region.clearSelection();
        await tester.pump();
        expect(_shownTerminal(tester).text, 'latest selection update');
        expect(scene.reads, hasLength(4));
        await _leaveTerminal(tester);
      });

      testWidgets('RAW drops a late response from the previous source', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        scene.holdReads = true;
        scene.scrollChanged();
        await scene.settle(tester);
        expect(scene.reads, hasLength(3));
        final stale = scene.reads.last;
        expect(stale.source, ReadSource.recentUnwrapped);
        await tester.tap(_terminalRawCell);
        await scene.settle(tester);
        expect(scene.reads, hasLength(4));
        expect(scene.reads.last.source, ReadSource.visible);
        scene.complete(scene.reads.last, text: 'raw current output');
        scene.complete(stale, text: 'stale readable output');
        await scene.settle(tester);
        expect(_shownTerminal(tester).text, 'raw current output');
        expect(scene.reads, hasLength(4));
        await _leaveTerminal(tester);
      });

      testWidgets('pausing suppresses reads until resume', (tester) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        scene.scrollChanged();
        await tester.pump(const Duration(seconds: 3));
        expect(scene.reads, hasLength(2));
        for (final state in [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await scene.settle(tester);
        expect(scene.reads, hasLength(3));
        await _leaveTerminal(tester);
      });

      testWidgets('identical malformed text is read again and parsed once', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        final cached = _shownTerminal(tester);
        scene.agentText = 'malformed fixture';
        for (final count in [3, 4, 5]) {
          await tester.pump(const Duration(seconds: 2));
          await scene.settle(tester);
          expect(scene.reads, hasLength(count));
          expect(scene.parsedTexts, [cached.text, 'malformed fixture']);
          expect(find.byType(FeedPaneReadBanner), findsOneWidget);
          expect(_shownTerminal(tester), same(cached));
        }
        scene.agentText = 'recovered output';
        await tester.pump(const Duration(seconds: 2));
        await scene.settle(tester);
        expect(scene.reads, hasLength(6));
        expect(scene.parsedTexts, [
          cached.text,
          'malformed fixture',
          'recovered output',
        ]);
        expect(find.byType(FeedPaneReadBanner), findsNothing);
        expect(_shownTerminal(tester).text, 'recovered output');
        await _leaveTerminal(tester);
      });

      testWidgets('switching to RAW clears selection and discards held rows', (
        tester,
      ) async {
        final scene = _TerminalScenario();
        await scene.openLiveTerminal(tester, theme);
        final cached = _shownTerminal(tester);
        _terminalSelection(tester).selectableRegion
            .selectAll(SelectionChangedCause.toolbar);
        await tester.pump();
        expect(_selectedTerminalText(tester), isNotNull);
        expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
        scene.agentText = 'held readable update';
        scene.scrollChanged();
        await scene.settle(tester);
        expect(scene.reads, hasLength(3));
        expect(_shownTerminal(tester), same(cached));
        scene.holdReads = true;
        await tester.tap(_terminalRawCell);
        await scene.settle(tester);
        expect(scene.reads, hasLength(4));
        expect(scene.reads.last.source, ReadSource.visible);
        expect(_selectedTerminalText(tester), isNull);
        expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
        expect(_shownTerminal(tester), same(cached));
        scene.complete(scene.reads.last, text: 'raw selected output');
        await scene.settle(tester);
        expect(_shownTerminal(tester).mode, TerminalMode.raw);
        expect(_shownTerminal(tester).text, 'raw selected output');
        expect(scene.reads, hasLength(4));
        await _leaveTerminal(tester);
      });
    });
  }
}
