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
  _TerminalScenario({this.status = AgentStatus.working, String? agentText})
    : agentText = agentText ?? _trmAgentText() {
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
        case ReadPaneOutput():
          reads.add(command);
          if (!holdReads) complete(command);
        default:
          fallback?.call(command, gateway);
      }
    };
  }

  final AgentStatus status;
  late final _FeedTestHarness harness;
  late final PaneStreamCoordinator coordinator;
  final settings = TerminalSettings();
  final reads = <ReadPaneOutput>[];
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
    await harness.syncMachineLive(
      _terminalHost,
      SessionSnapshot(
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
      ),
    );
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
                    (command.paneId == 'shell' ? _trmShellText() : agentText),
                revision: 0,
                truncated: truncated,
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
        await scene.capture(tester, theme, 'TRM-OFFLINE');
        await tester.pump(const Duration(seconds: 3));
        expect(scene.reads.skip(before).map((cmd) => cmd.lines), [1000]);
        await _leaveTerminal(tester);
      });

      testWidgets('read-only prompt and wide mockup states', (tester) async {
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
          await scene.capture(tester, theme, 'TRM-PANE-CLOSED');
          await _leaveTerminal(tester);
        },
      );

      testWidgets(
        'ANSI single-flight, event coalescing, selection hold, stale drop and pause',
        (tester) async {
          final scene = _TerminalScenario()..holdReads = true;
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
          scene.complete(scene.reads.last);
          await scene.settle(tester);
          if (scene.reads.length > 2) {
            scene.complete(scene.reads.last);
            await scene.settle(tester);
          }
          final old = _shownTerminal(tester);
          await tester.longPress(
            find.textContaining('reconnect_flushes_pending'),
          );
          await tester.pump();
          final region = tester
              .state<SelectionAreaState>(find.byType(SelectionArea))
              .selectableRegion;
          region.selectAll();
          await tester.pump();
          final before = scene.reads.length;
          void scrollEvent() => scene.targeted(
            SubscriptionEventKind.paneScrollChanged,
            const PaneScrollChangedEvent(
              paneId: 'agent',
              workspaceId: _terminalWorkspace,
              scroll: _terminalScroll,
            ),
          );
          scrollEvent();
          scene.targeted(
            SubscriptionEventKind.paneAgentStatusChanged,
            PaneAgentStatusChangedSubscriptionEvent(
              paneId: 'agent',
              workspaceId: _terminalWorkspace,
              agentStatus: AgentStatus.blocked,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 99));
          expect(scene.reads.length, before);
          await tester.pump(const Duration(milliseconds: 1));
          expect(scene.reads.length, before + 1);
          scrollEvent();
          scrollEvent();
          await tester.pump(const Duration(milliseconds: 150));
          expect(scene.reads.length, before + 1);
          scene.complete(scene.reads.last, text: 'selection held update');
          await scene.settle(tester);
          expect(_shownTerminal(tester).text, old.text);
          expect(scene.reads.length, before + 2);
          region.clearSelection();
          await tester.pump();
          expect(_shownTerminal(tester).text, 'selection held update');

          final stale = scene.reads.last;
          await tester.tap(_terminalRawCell);
          await scene.settle(tester);
          expect(scene.reads.last.source, ReadSource.visible);
          scene.complete(scene.reads.last, text: 'raw current output');
          scene.complete(stale, text: 'stale readable output');
          await scene.settle(tester);
          expect(_shownTerminal(tester).text, 'raw current output');
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          final whilePaused = scene.reads.length;
          scrollEvent();
          await tester.pump(const Duration(seconds: 3));
          expect(scene.reads.length, whilePaused);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await scene.settle(tester);
          expect(scene.reads.length, greaterThan(whilePaused));
          await _leaveTerminal(tester);
        },
      );
    });
  }
}
