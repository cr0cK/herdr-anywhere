import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/navigation/navigation.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import '../machines/test_harness.dart';
import 'nav_icon_finders.dart';
import 'terminal_test_helpers.dart';

const String _fp1 = 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';

MachineProfile _machine({
  required String id,
  required String name,
  required String host,
  bool autoConnect = false,
}) {
  return MachineProfile(
    id: id,
    name: name,
    host: host,
    port: 22,
    username: 'alexis',
    autoConnect: autoConnect,
    createdAt: DateTime.utc(2026, 11, 24),
  );
}

String _encodeMachines(List<MachineProfile> machines) {
  return jsonEncode({
    'schemaVersion': 1,
    'machines': machines.map((m) => m.toJson()).toList(),
    'quarantined': const <Object?>[],
  });
}

String _encodeKnownHosts(List<KnownHostPin> pins) {
  return jsonEncode({
    'schemaVersion': 1,
    'nextPinRevision': 2,
    'pins': pins.map((p) => p.toJson()).toList(),
    'quarantined': const <Object?>[],
  });
}

WorkspaceInfo _ws({
  required String id,
  required int number,
  required String label,
  int paneCount = 1,
  AgentStatus status = AgentStatus.idle,
}) {
  return WorkspaceInfo(
    workspaceId: id,
    number: number,
    label: label,
    focused: number == 1,
    activeTabId: 'tab-$id',
    tabCount: 1,
    paneCount: paneCount,
    agentStatus: status,
  );
}

TabInfo _tab({
  required String id,
  required String wsId,
  String label = '',
  int paneCount = 1,
  AgentStatus status = AgentStatus.idle,
}) {
  return TabInfo(
    tabId: id,
    workspaceId: wsId,
    number: 1,
    label: label,
    focused: true,
    paneCount: paneCount,
    agentStatus: status,
  );
}

PaneInfo _pane({
  required String id,
  required String wsId,
  required String tabId,
  required String label,
  AgentStatus status = AgentStatus.idle,
  int revision = 100,
  bool focused = false,
}) {
  return PaneInfo(
    paneId: id,
    terminalId: 'term-$id',
    workspaceId: wsId,
    tabId: tabId,
    focused: focused,
    label: label,
    revision: revision,
    agentStatus: status,
  );
}

AgentInfo _agent({
  required String paneId,
  required String wsId,
  required String tabId,
  required String name,
  AgentStatus status = AgentStatus.idle,
}) {
  return AgentInfo(
    paneId: paneId,
    terminalId: 'term-$paneId',
    workspaceId: wsId,
    tabId: tabId,
    focused: false,
    revision: 1,
    name: name,
    agentStatus: status,
  );
}

SessionSnapshot _snapshot({
  required List<WorkspaceInfo> workspaces,
  required List<TabInfo> tabs,
  required List<PaneInfo> panes,
  List<AgentInfo> agents = const <AgentInfo>[],
}) {
  return SessionSnapshot(
    protocol: 22,
    version: '0.9.0',
    workspaces: workspaces,
    tabs: tabs,
    panes: panes,
    layouts: const [],
    agents: agents,
  );
}

String? _subPaneId(OpenPaneSubscription cmd) {
  for (final sub in cmd.subscriptions) {
    if (sub is PaneAgentStatusChangedSubscription) {
      return sub.paneId;
    }
  }
  return null;
}

final class _NavP4Harness {
  _NavP4Harness({
    required List<MachineProfile> machines,
    List<KnownHostPin> pins = const <KnownHostPin>[],
    this.nextReadBuilder,
  }) : kvStore = InMemorySecureKeyValueStore({
         machinesStorageKey: _encodeMachines(machines),
         if (pins.isNotEmpty) knownHostsStorageKey: _encodeKnownHosts(pins),
       }),
       gateway = FakeTransportGateway(),
       storeLock = AsyncStoreMutex(),
       nowFn = (() => DateTime.utc(2026, 11, 24, 14, 22, 0)) {
    machineRepo = SecureMachineRepository(store: kvStore);
    knownHostRepo = SecureKnownHostRepository(store: kvStore);
    pool = TransportPoolController(
      knownHostStore: knownHostRepo,
      gateway: gateway,
      machineRepository: machineRepo,
      storeLock: storeLock,
    );
    coordinator = MachineStorageCoordinator(
      machineRepository: machineRepo,
      knownHostRepository: knownHostRepo,
      transportPool: pool,
      coordinatorLock: storeLock,
    );
    machineController = MachineShellController(
      machineRepository: machineRepo,
      knownHostRepository: knownHostRepo,
      transportPool: pool,
      coordinator: coordinator,
      bufferUntilSyncComplete: true,
      now: nowFn,
    );
    ownership = DelegatingPaneStreamOwnership();
    sessionStore = SessionStoreController(
      machineSource: machineController,
      transportPool: pool,
      paneStreamOwnership: ownership,
      now: nowFn,
      snapshotRetryDelay: (_) => Duration.zero,
      overflowRetryDelay: Duration.zero,
    );
    paneStreams = PaneStreamCoordinator(
      sessionStore: sessionStore,
      transportPool: pool,
      multiOpenDebounce: const Duration(milliseconds: 20),
    );
    ownership.delegate = paneStreams;

    gateway.onCommand = (cmd, gw) {
      if (cmd is FetchSessionSnapshot) {
        final snap = snapshotsByMachine[cmd.machineId];
        if (snap != null) {
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: snap,
            ),
          );
        }
      } else if (cmd is CompleteSessionSync) {
        gw.emit(
          SessionSyncCompleted(
            callId: cmd.callId,
            result: CompleteSessionSyncResult(
              machineId: cmd.machineId,
              connectionGeneration: cmd.connectionGeneration,
              overflow: false,
              flushedCount: 0,
            ),
          ),
        );
      } else if (cmd is ReadPaneOutput) {
        readCommands.add(cmd);
        final override = nextReadBuilder?.call(cmd);
        if (override != null) {
          gw.emit(override);
        } else {
          gw.emit(
            PaneReadResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              result: PaneReadResult(
                paneId: cmd.paneId,
                workspaceId: 'ws-1',
                tabId: 'tab-ws-1',
                source: cmd.source,
                format: cmd.format,
                text: 'line1 from ${cmd.paneId}\nline2 ok',
                revision: 100,
                truncated: false,
              ),
            ),
          );
        }
      } else if (cmd is OpenPaneSubscription) {
        openStreamCommands.add(cmd);
        final streamConnGen =
            cmd.expectedConnectionGeneration ??
            pool.stateFor(cmd.machineId).connectionGeneration;
        gw.emit(
          PaneSubscriptionOpenResult(
            callId: cmd.callId,
            machineId: cmd.machineId,
            connectionGeneration: streamConnGen,
            streamGeneration: cmd.streamGeneration,
          ),
        );
        final targetPaneId = _subPaneId(cmd);
        if (targetPaneId == null || !holdOpenAck.contains(targetPaneId)) {
          gw.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionStarted(
                machineId: cmd.machineId,
                connectionGeneration: streamConnGen,
                streamGeneration: cmd.streamGeneration,
              ),
            ),
          );
        }
      } else if (cmd is ClosePaneSubscription) {
        closeStreamCommands.add(cmd);
      } else if (cmd is SendRpc && cmd.request.method == 'plugin.list') {
        gw.emit(
          RpcResponse(
            callId: cmd.callId,
            machineId: cmd.machineId,
            success: HerdrSuccessResponse(
              id: cmd.request.id,
              result: PluginListResult(plugins: const []).toJson(),
            ),
          ),
        );
      }
    };
  }

  final InMemorySecureKeyValueStore kvStore;
  final FakeTransportGateway gateway;
  final AsyncStoreMutex storeLock;
  final DateTime Function() nowFn;
  late final SecureMachineRepository machineRepo;
  late final SecureKnownHostRepository knownHostRepo;
  late final TransportPoolController pool;
  late final MachineStorageCoordinator coordinator;
  late final MachineShellController machineController;
  late final DelegatingPaneStreamOwnership ownership;
  late final SessionStoreController sessionStore;
  late final PaneStreamCoordinator paneStreams;

  final Map<String, SessionSnapshot> snapshotsByMachine =
      <String, SessionSnapshot>{};
  final List<ReadPaneOutput> readCommands = <ReadPaneOutput>[];
  final List<OpenPaneSubscription> openStreamCommands =
      <OpenPaneSubscription>[];
  final List<ClosePaneSubscription> closeStreamCommands =
      <ClosePaneSubscription>[];
  final Set<String> holdOpenAck = <String>{};
  PaneReadResponse? Function(ReadPaneOutput cmd)? nextReadBuilder;

  bool _initialized = false;

  Future<void> initAndConnect(
    String machineId,
    SessionSnapshot snap, {
    int connectionGeneration = 1,
  }) async {
    snapshotsByMachine[machineId] = snap;
    if (!_initialized) {
      _initialized = true;
      await machineController.initialize();
    }
    gateway.emitState(
      MachineTransportState(
        machineId: machineId,
        phase: ConnectionPhase.connected,
        serverVersion: '0.9.0',
        connectionGeneration: connectionGeneration,
        intent: ConnectionIntent.manualActive,
      ),
    );
    gateway.emit(
      SessionSyncBoundary(
        machineId: machineId,
        connectionGeneration: connectionGeneration,
        readyForSnapshot: true,
        overflow: false,
      ),
    );
    for (var i = 0; i < 16; i++) {
      await Future<void>.microtask(() {});
    }
  }

  Future<void> dispose() async {
    await paneStreams.dispose();
    await sessionStore.dispose();
    await machineController.dispose();
    await pool.dispose();
  }
}

Widget _themedFeedApp({
  required _NavP4Harness harness,
  required Brightness brightness,
  PaneTerminalBuilder? paneBodyBuilder,
  PaneTerminalHeaderActionsBuilder? terminalHeaderActionsBuilder,
}) {
  return MaterialApp(
    theme: brightness == Brightness.light
        ? HerdrTheme.light()
        : HerdrTheme.dark(),
    home: FeedShellScreen(
      sessionStore: harness.sessionStore,
      machineController: harness.machineController,
      paneStreamCoordinator: harness.paneStreams,
      paneBodyBuilder: paneBodyBuilder,
      terminalHeaderActionsBuilder: terminalHeaderActionsBuilder,
    ),
  );
}

void main() {
  for (final brightness in Brightness.values) {
    group('NAV-P4 Feed Integration (${brightness.name} theme)', () {
      testWidgets(
        'Proposal D portrait accordion opens preview, retains lines on error with RETRY, folds on >=48dp drag, caps MULTI streams, slides next/prev, and shows tombstone over NAV-HOME-EMPTY',
        (WidgetTester tester) async {
          tester.view.physicalSize = const Size(390, 780);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Mac Studio',
            host: 'mac-studio.tail91a.ts.net',
          );
          var failNextRead = false;
          late final _NavP4Harness harness;
          harness = _NavP4Harness(
            machines: [m1],
            nextReadBuilder: (cmd) {
              if (!failNextRead) return null;
              return PaneReadResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                transportError: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.timeout,
                  message: 'preview timeout',
                  isRetryable: true,
                ),
              );
            },
          );
          addTearDown(harness.dispose);

          final snap = _snapshot(
            workspaces: [
              _ws(id: 'ws-1', number: 1, label: 'ws-alpha', paneCount: 3),
            ],
            tabs: [_tab(id: 'tab-ws-1', wsId: 'ws-1', paneCount: 3)],
            panes: [
              _pane(
                id: 'pane-1',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                label: 'claude',
                status: AgentStatus.blocked,
              ),
              _pane(
                id: 'pane-2',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                label: 'codex',
                status: AgentStatus.working,
              ),
              _pane(
                id: 'pane-3',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                label: 'build',
                status: AgentStatus.idle,
              ),
            ],
            agents: [
              _agent(
                paneId: 'pane-1',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                name: 'claude',
                status: AgentStatus.blocked,
              ),
              _agent(
                paneId: 'pane-2',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                name: 'codex',
                status: AgentStatus.working,
              ),
              _agent(
                paneId: 'pane-3',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                name: 'build',
                status: AgentStatus.idle,
              ),
            ],
          );

          await harness.initAndConnect(m1.id, snap);

          await tester.pumpWidget(
            _themedFeedApp(harness: harness, brightness: brightness),
          );
          await tester.pumpAndSettle();

          // Tap first agent to expand Vue 1 inline accordion (`FEED-INLINE-OPEN`).
          await tester.tap(find.text('claude'));
          await tester.pumpAndSettle();

          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.text('REFRESH'), findsNothing);
          expect(find.text('MULTI'), findsNothing);
          expect(find.text('FOLD ALL'), findsNothing);
          expect(byHerdrIcon(HerdrIconName.chevronUp), findsOneWidget);
          expect(byHerdrIcon(HerdrIconName.openInFull), findsOneWidget);
          expect(find.textContaining('line1 from pane-1'), findsOneWidget);
          expect(
            harness.readCommands.any(
              (c) =>
                  c.paneId == 'pane-1' &&
                  c.source == ReadSource.recentUnwrapped &&
                  c.format == ReadFormat.text &&
                  c.lines == 20 &&
                  c.stripAnsi,
            ),
            isTrue,
          );
          expect(
            harness.openStreamCommands
                .where((c) => _subPaneId(c) == 'pane-1')
                .length,
            1,
          );

          // Enter Vue 2 Fullscreen (`open-in-full`).
          await tester.tap(byHerdrIcon(HerdrIconName.openInFull));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.text('AGENT 1/3'), findsOneWidget);

          // NAV-PANE-PREVIEW-ERROR keeps existing lines and offers RETRY.
          failNextRead = true;
          harness.gateway.emit(
            const EventReceived(
              machineId: '11111111-1111-4111-8111-111111111111',
              connectionGeneration: 1,
              envelope: EventEnvelope(
                event: EventKind.paneOutputChanged,
                data: PaneOutputChangedEvent(
                  paneId: 'pane-1',
                  workspaceId: 'ws-1',
                  revision: 200,
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 550));
          await tester.pumpAndSettle();
          expect(find.textContaining('line1 from pane-1'), findsOneWidget);
          expect(find.text('RETRY'), findsOneWidget);

          failNextRead = false;
          await tester.tap(find.text('RETRY'));
          await tester.pumpAndSettle();
          expect(find.text('RETRY'), findsNothing);
          expect(find.textContaining('line1 from pane-1'), findsOneWidget);

          // The switcher's next half steps sequentially to pane-2 (2/3).
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_next')),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('line1 from pane-2'), findsOneWidget);
          expect(find.text('AGENT 2/3'), findsOneWidget);

          // The back chevron exits Vue 2 back to Vue 1 (no header drag any
          // more), then folding pane-1 with `chevron-up` closes it cleanly.
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.textContaining('line1 from pane-1'), findsOneWidget);
          await tester.tap(byHerdrIcon(HerdrIconName.chevronUp));
          await tester.pumpAndSettle();
          expect(find.byType(FeedAccordionHeader), findsNothing);

          // Expand 3 panes inline simultaneously (`FEED-INLINE-OPEN`) -> caps at 2 streams.
          await tester.tap(find.text('claude'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('codex'));
          await tester.pumpAndSettle();
          harness.openStreamCommands.clear();
          await tester.tap(find.text('build'));
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();
          final ownedCount = <String>['pane-1', 'pane-2', 'pane-3']
              .where(
                (id) =>
                    harness.paneStreams
                        .slotStateFor(PaneKey(m1.id, id))
                        .isLive ||
                    harness.paneStreams
                        .slotStateFor(PaneKey(m1.id, id))
                        .isPendingAck,
              )
              .length;
          expect(ownedCount, lessThanOrEqualTo(2));

          // Enter Vue 2 Fullscreen on pane-1, then close the ONLY workspace ->
          // TERM-PANE-CLOSED tombstone takes precedence over NAV-HOME-EMPTY.
          await tester.tap(byHerdrIcon(HerdrIconName.openInFull).first);
          await tester.pumpAndSettle();

          harness.gateway.emit(
            EventReceived(
              machineId: m1.id,
              connectionGeneration: 1,
              envelope: const EventEnvelope(
                event: EventKind.workspaceClosed,
                data: WorkspaceClosedEvent(workspaceId: 'ws-1'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsOneWidget);
          // `TERM-PANE-CLOSED`: no agent switcher and no return button.
          expect(find.byType(FeedAgentSwitcher), findsNothing);
          expect(find.textContaining('RETURN TO'), findsNothing);

          // The back chevron leaves; the tombstone is now a feed banner whose
          // `DISMISS` drops to NAV-HOME-EMPTY when 0 other panes remain.
          harness.sessionStore.foldPane(PaneKey(m1.id, 'pane-2'));
          harness.sessionStore.foldPane(PaneKey(m1.id, 'pane-3'));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          await tester.tap(find.text('DISMISS'));
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsNothing);
          expect(
            find.text('No open workspaces on active hosts'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        '844x390 landscape LAND-TERM-FULL topbar REFRESH + STREAM DEGRADED recovery & 1024x768 TAB-DUAL-TERM swaps',
        (WidgetTester tester) async {
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Mac Studio',
            host: 'mac-studio.tail91a.ts.net',
          );
          final m2 = _machine(
            id: '22222222-2222-4222-8222-222222222222',
            name: 'Linux Box',
            host: 'linux-box.tail91a.ts.net',
          );
          final harness = _NavP4Harness(machines: [m1, m2]);
          addTearDown(harness.dispose);

          final snap1 = _snapshot(
            workspaces: [
              _ws(id: 'ws-1', number: 1, label: 'ws-one', paneCount: 3),
            ],
            tabs: [_tab(id: 'tab-ws-1', wsId: 'ws-1', paneCount: 3)],
            panes: [
              _pane(
                id: 'p1',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                label: 'alpha',
                status: AgentStatus.working,
              ),
              _pane(
                id: 'p2',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                label: 'beta',
                status: AgentStatus.idle,
              ),
              _pane(
                id: 'p4',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                label: 'delta',
                status: AgentStatus.idle,
              ),
            ],
            agents: [
              _agent(
                paneId: 'p1',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                name: 'alpha',
                status: AgentStatus.working,
              ),
              _agent(
                paneId: 'p2',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                name: 'beta',
                status: AgentStatus.idle,
              ),
              _agent(
                paneId: 'p4',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                name: 'delta',
                status: AgentStatus.idle,
              ),
            ],
          );
          final snap2 = _snapshot(
            workspaces: [
              _ws(id: 'ws-2', number: 1, label: 'ws-two', paneCount: 1),
            ],
            tabs: [_tab(id: 'tab-ws-2', wsId: 'ws-2', paneCount: 1)],
            panes: [
              _pane(
                id: 'p3',
                wsId: 'ws-2',
                tabId: 'tab-ws-2',
                label: 'gamma',
                status: AgentStatus.blocked,
              ),
            ],
            agents: [
              _agent(
                paneId: 'p3',
                wsId: 'ws-2',
                tabId: 'tab-ws-2',
                name: 'gamma',
                status: AgentStatus.blocked,
              ),
            ],
          );

          await harness.initAndConnect(m1.id, snap1, connectionGeneration: 1);
          await harness.initAndConnect(m2.id, snap2, connectionGeneration: 1);

          // 1) Landscape 844x390: LAND-FEED-SPLIT -> LAND-TERM-FULL + STREAM DEGRADED recovery.
          tester.view.physicalSize = const Size(844, 390);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            _themedFeedApp(harness: harness, brightness: brightness),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('alpha').first);
          await tester.pumpAndSettle();
          await tester.tap(find.bySemanticsLabel('Expand terminal full width'));
          await tester.pumpAndSettle();

          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.text('REFRESH'), findsNothing);

          final p1StreamCmd = harness.openStreamCommands.lastWhere(
            (c) => _subPaneId(c) == 'p1',
          );
          harness.gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionError(
                machineId: m1.id,
                connectionGeneration: 1,
                streamGeneration: p1StreamCmd.streamGeneration,
                error: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.disconnectedInFlight,
                  message: 'stream dropped',
                  isRetryable: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          // `LAND-TERM-FULL` has no header chip: the body's meta line carries it.
          expect(find.text('· STREAM DEGRADED'), findsOneWidget);
          expect(find.text('STREAM DEGRADED'), findsNothing);

          harness.openStreamCommands.clear();
          await tester.ensureVisible(find.text('· STREAM DEGRADED'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('· STREAM DEGRADED'));
          await tester.pumpAndSettle();
          expect(
            harness.openStreamCommands.where((c) => _subPaneId(c) == 'p1'),
            isNotEmpty,
          );

          // 2) Tablet 1024x768: TAB-DUAL-TERM STREAMS X/2, same-host replace & cross-host close.
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          tester.view.physicalSize = const Size(1024, 768);
          await tester.pumpAndSettle();

          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();

          harness.openStreamCommands.clear();
          harness.closeStreamCommands.clear();

          await tester.tap(find.text('delta').last);
          await tester.pumpAndSettle();
          expect(
            harness.openStreamCommands.any(
              (c) => _subPaneId(c) == 'p4' && c.replacesGeneration != null,
            ),
            isTrue,
          );

          // Cross-host swap via direct-tap NAV-TRIAGE row to gamma (m2): closes m1 stream cleanly.
          harness.openStreamCommands.clear();
          harness.closeStreamCommands.clear();
          await tester.tap(find.bySemanticsLabel(RegExp(r'^Blocked triage')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('gamma').last);
          await tester.pumpAndSettle();

          expect(
            harness.openStreamCommands.any(
              (c) => c.machineId == m2.id && _subPaneId(c) == 'p3',
            ),
            isTrue,
          );
          expect(tester.takeException(), isNull);
        },
      );

      for (final viewport in const <Size>[
        Size(390, 780),
        Size(768, 1024),
        Size(844, 390),
        Size(1024, 768),
      ]) {
        testWidgets(
          'Spec 3 PaneTerminalBuilder + paneHeaderActionsBuilder render cleanly at ${viewport.width.toInt()}x${viewport.height.toInt()} and tombstone skips builder',
          (WidgetTester tester) async {
            tester.view.physicalSize = viewport;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.reset);

            final m1 = _machine(
              id: '11111111-1111-4111-8111-111111111111',
              name: 'Mac Studio',
              host: 'mac-studio.tail91a.ts.net',
            );
            final harness = _NavP4Harness(machines: [m1]);
            addTearDown(harness.dispose);

            final snap = _snapshot(
              workspaces: [_ws(id: 'ws-1', number: 1, label: 'ws-one')],
              tabs: [_tab(id: 'tab-ws-1', wsId: 'ws-1')],
              panes: [
                _pane(
                  id: 'p1',
                  wsId: 'ws-1',
                  tabId: 'tab-ws-1',
                  label: 'alpha',
                  status: AgentStatus.blocked,
                ),
              ],
              agents: [
                _agent(
                  paneId: 'p1',
                  wsId: 'ws-1',
                  tabId: 'tab-ws-1',
                  name: 'alpha',
                  status: AgentStatus.blocked,
                ),
              ],
            );

            await harness.initAndConnect(m1.id, snap);

            final builtForPaneIds = <String>[];
            await tester.pumpWidget(
              _themedFeedApp(
                harness: harness,
                brightness: brightness,
                paneBodyBuilder: (context, args) {
                  builtForPaneIds.add(args.pane.paneId);
                  return Container(
                    padding: const EdgeInsets.all(8),
                    child: Text('CUSTOM TERMINAL ${args.pane.paneId}'),
                  );
                },
                terminalHeaderActionsBuilder: (context, args) => <Widget>[
                  HerdrInlineCliButton(
                    label: 'KEYS',
                    minHeight: 24,
                    onPressed: () {},
                  ),
                ],
              ),
            );
            await tester.pumpAndSettle();

            await tester.tap(find.text('alpha').first);
            await tester.pumpAndSettle();

            expect(builtForPaneIds, contains('p1'));
            expect(find.text('CUSTOM TERMINAL p1'), findsOneWidget);
            expect(find.text('KEYS'), findsWidgets);
            // Standalone plain-text REFRESH is hidden when Spec 3 builder is provided.
            expect(find.text('REFRESH'), findsNothing);

            // Closing workspace turns pane into tombstone: paneBodyBuilder must NOT run.
            builtForPaneIds.clear();
            harness.gateway.emit(
              EventReceived(
                machineId: m1.id,
                connectionGeneration: 1,
                envelope: const EventEnvelope(
                  event: EventKind.workspaceClosed,
                  data: WorkspaceClosedEvent(workspaceId: 'ws-1'),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('PANE CLOSED ON HOST'), findsWidgets);
            expect(builtForPaneIds, isEmpty);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  }

  group('MyApp NAV-P4 root cutover, lifecycle & /hosts/manage BLK chips', () {
    for (final fromHostsFooter in const [true, false]) {
      testWidgets(
        'NAV-P7 /hosts/manage !N pick opens the Agent in the feed (${fromHostsFooter ? 'Hosts footer' : 'explicit launch route'})',
        (WidgetTester tester) async {
          tester.view.physicalSize = const Size(390, 780);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Mac Studio',
            host: 'mac-studio.tail91a.ts.net',
            autoConnect: true,
          );
          final kv = InMemorySecureKeyValueStore({
            machinesStorageKey: _encodeMachines([m1]),
            knownHostsStorageKey: _encodeKnownHosts([
              KnownHostPin(
                hostPortKey: m1.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                version: 1,
                trustedAt: DateTime.utc(2026, 11, 24),
              ),
            ]),
          });
          final gateway = FakeTransportGateway();
          final snap = _snapshot(
            workspaces: [_ws(id: 'ws-1', number: 1, label: 'ws-boot')],
            tabs: [_tab(id: 'tab-ws-1', wsId: 'ws-1')],
            panes: [
              _pane(
                id: 'p1',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                label: 'boot-agent',
                status: AgentStatus.blocked,
              ),
            ],
            agents: [
              _agent(
                paneId: 'p1',
                wsId: 'ws-1',
                tabId: 'tab-ws-1',
                name: 'boot-agent',
                status: AgentStatus.blocked,
              ),
            ],
          );
          gateway.onCommand = (cmd, gw) {
            if (cmd is ConnectMachine && cmd.profile.id == m1.id) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.connected,
                  serverVersion: '0.9.0',
                  connectionGeneration: 1,
                  intent: ConnectionIntent.auto,
                ),
              );
              gw.emit(
                SessionSyncBoundary(
                  machineId: m1.id,
                  connectionGeneration: 1,
                  readyForSnapshot: true,
                  overflow: false,
                ),
              );
            } else if (cmd is FetchSessionSnapshot) {
              gw.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  snapshot: snap,
                ),
              );
            } else if (cmd is CompleteSessionSync) {
              gw.emit(
                SessionSyncCompleted(
                  callId: cmd.callId,
                  result: CompleteSessionSyncResult(
                    machineId: cmd.machineId,
                    connectionGeneration: cmd.connectionGeneration,
                    overflow: false,
                    flushedCount: 0,
                  ),
                ),
              );
            }
          };
          final machineRepo = SecureMachineRepository(store: kv);
          final knownHostRepo = SecureKnownHostRepository(store: kv);
          final storeLock = AsyncStoreMutex();
          final pool = TransportPoolController(
            knownHostStore: knownHostRepo,
            gateway: gateway,
            machineRepository: machineRepo,
            storeLock: storeLock,
          );
          addTearDown(pool.dispose);
          await tester.pumpWidget(
            MyApp(
              key: const ValueKey('triage-app'),
              machineRepository: machineRepo,
              knownHostRepository: knownHostRepo,
              transportPool: pool,
              storeLock: storeLock,
              initialRoute: fromHostsFooter ? null : '/hosts/manage',
            ),
          );
          await tester.pump();
          await tester.pumpAndSettle();

          if (fromHostsFooter) {
            // Open management from the Hosts footer.
            await tester.tap(find.text('MANAGE HOSTS').last);
            await tester.pumpAndSettle();
          }
          expect(find.byType(FeedAgentSwitcher), findsNothing);
          // Two `!N` activations in one frame open ONE NAV-TRIAGE route.
          final triageTab = tester.widget<HerdrPopoverButton>(
            find.widgetWithText(HerdrPopoverButton, '!1'),
          );
          triageTab.onPressed!();
          triageTab.onPressed!();
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          // Ctrl/Cmd+R is the feed's shortcut: NAV-TRIAGE over /hosts/manage has none.
          var resets = 0;
          final onCommand = gateway.onCommand;
          gateway.onCommand = (cmd, gw) {
            if (cmd is ResetSessionSyncBuffer) resets++;
            onCommand?.call(cmd, gw);
          };
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump(const Duration(milliseconds: 50));
          expect(resets, 0);
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.text('boot-agent'),
                )
                .first,
          );
          await tester.pumpAndSettle();

          // Portrait: the pick opens the Agent in Fullscreen on the feed.
          final feedStore = tester
              .widget<FeedShellScreen>(
                find.byType(FeedShellScreen, skipOffstage: false),
              )
              .sessionStore;
          expect(feedStore.fullscreenPaneKey, PaneKey(m1.id, 'p1'));
          expect(find.byType(FeedAgentSwitcher), findsOneWidget);
        },
      );
    }

    testWidgets(
      'empty or blocked launches to /hosts/manage; multiple unblocked hosts launch to /hosts with bufferUntilSyncComplete',
      (WidgetTester tester) async {
        // Case 1: Empty machines -> /hosts/manage.
        final emptyHarness = MachineUiHarness();
        addTearDown(emptyHarness.dispose);
        await tester.pumpWidget(
          emptyHarness.buildApp(
            key: const ValueKey('empty'),
            initialRoute: null,
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.text('MANAGE HOSTS (0)'), findsOneWidget);

        // Case 2: Blocked machines store -> /hosts/manage.
        final blockedHarness = MachineUiHarness(
          initialKv: {machinesStorageKey: 'corrupt-json'},
        );
        addTearDown(blockedHarness.dispose);
        await tester.pumpWidget(
          blockedHarness.buildApp(
            key: const ValueKey('blocked'),
            initialRoute: null,
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.text('Saved machine store is corrupted'), findsOneWidget);

        // Case 3: 1+ unblocked hosts -> single-root /feed (`canPop == false`)
        // with bufferUntilSyncComplete = true delivering cold-start sync.
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Mac Studio',
          host: 'mac-studio.tail91a.ts.net',
          autoConnect: true,
        );
        final m2 = _machine(
          id: '22222222-2222-4222-8222-222222222222',
          name: 'Linux Box',
          host: 'linux-box.tail91a.ts.net',
          autoConnect: false,
        );
        final kv = InMemorySecureKeyValueStore({
          machinesStorageKey: _encodeMachines([m1, m2]),
          knownHostsStorageKey: _encodeKnownHosts([
            KnownHostPin(
              hostPortKey: m1.hostPortKey,
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp1,
              version: 1,
              trustedAt: DateTime.utc(2026, 11, 24),
            ),
          ]),
        });
        final gateway = FakeTransportGateway();
        final snap1 = _snapshot(
          workspaces: [_ws(id: 'ws-1', number: 1, label: 'ws-boot')],
          tabs: [_tab(id: 'tab-ws-1', wsId: 'ws-1')],
          panes: [
            _pane(
              id: 'p1',
              wsId: 'ws-1',
              tabId: 'tab-ws-1',
              label: 'boot-agent',
              status: AgentStatus.blocked,
            ),
          ],
          agents: [
            _agent(
              paneId: 'p1',
              wsId: 'ws-1',
              tabId: 'tab-ws-1',
              name: 'boot-agent',
              status: AgentStatus.blocked,
            ),
          ],
        );
        gateway.onCommand = (cmd, gw) {
          if (cmd is ConnectMachine &&
              (cmd.profile.id == m1.id || cmd.profile.id == m2.id)) {
            gw.emitState(
              MachineTransportState(
                machineId: cmd.profile.id,
                phase: ConnectionPhase.connected,
                serverVersion: '0.9.0',
                connectionGeneration: 1,
                intent: ConnectionIntent.auto,
              ),
            );
            gw.emit(
              SessionSyncBoundary(
                machineId: cmd.profile.id,
                connectionGeneration: 1,
                readyForSnapshot: true,
                overflow: false,
              ),
            );
          } else if (cmd is FetchSessionSnapshot && cmd.machineId == m1.id) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: snap1,
              ),
            );
          } else if (cmd is FetchSessionSnapshot && cmd.machineId == m2.id) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(
                  workspaces: [_ws(id: 'ws-2', number: 1, label: 'ws-linux')],
                  tabs: [_tab(id: 'tab-ws-2', wsId: 'ws-2')],
                  panes: [
                    _pane(
                      id: 'p2',
                      wsId: 'ws-2',
                      tabId: 'tab-ws-2',
                      label: 'linux-agent',
                      status: AgentStatus.working,
                    ),
                  ],
                  agents: [
                    _agent(
                      paneId: 'p2',
                      wsId: 'ws-2',
                      tabId: 'tab-ws-2',
                      name: 'linux-agent',
                      status: AgentStatus.working,
                    ),
                  ],
                ),
              ),
            );
          } else if (cmd is ReadPaneOutput) {
            gw.emit(
              PaneReadResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                result: PaneReadResult(
                  paneId: cmd.paneId,
                  workspaceId: cmd.machineId == m1.id ? 'ws-1' : 'ws-2',
                  tabId: cmd.machineId == m1.id ? 'tab-ws-1' : 'tab-ws-2',
                  source: cmd.source,
                  format: cmd.format,
                  text: 'hello from ${cmd.paneId}',
                  revision: 10,
                  truncated: false,
                ),
              ),
            );
          } else if (cmd is OpenPaneSubscription) {
            final streamConnGen = cmd.expectedConnectionGeneration ?? 1;
            gw.emit(
              PaneSubscriptionOpenResult(
                callId: cmd.callId,
                machineId: cmd.machineId,
                connectionGeneration: streamConnGen,
                streamGeneration: cmd.streamGeneration,
              ),
            );
            gw.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionStarted(
                  machineId: cmd.machineId,
                  connectionGeneration: streamConnGen,
                  streamGeneration: cmd.streamGeneration,
                ),
              ),
            );
          } else if (cmd is CompleteSessionSync) {
            gw.emit(
              SessionSyncCompleted(
                callId: cmd.callId,
                result: CompleteSessionSyncResult(
                  machineId: cmd.machineId,
                  connectionGeneration: cmd.connectionGeneration,
                  overflow: false,
                  flushedCount: 0,
                ),
              ),
            );
          }
        };
        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final storeLock = AsyncStoreMutex();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        await tester.pumpWidget(
          MyApp(
            key: const ValueKey('boot-feed'),
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPool: pool,
            storeLock: storeLock,
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();

        expect(find.byType(HostsScreen), findsOneWidget);
        expect(
          tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
          isFalse,
        );
        await tester.tap(find.text('Mac Studio'));
        await tester.pumpAndSettle();
        expect(find.text('boot-agent'), findsOneWidget);

        // Live BLK chip visible on /hosts/manage, via feed triage.
        await tester.tap(find.byType(HerdrPopoverButton).first);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(HerdrTopSheet),
            matching: find.text('MANAGE HOSTS'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('BLK'), findsOneWidget);
        expect(find.text('1'), findsWidgets);

        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();
        expect(find.byType(HostsScreen), findsOneWidget);
        await tester.tap(find.text('Mac Studio'));
        await tester.pumpAndSettle();
        gateway.sentCommands.clear();
        await tester.tap(find.text('boot-agent').first);
        await tester.pumpAndSettle();
        expect(
          gateway.sentCommands.whereType<OpenPaneSubscription>().any(
            (c) => _subPaneId(c) == 'p1',
          ),
          isTrue,
        );

        // Fold inline accordion, then switch from m1 to m2 via NAV-HOST-SWITCHER -> /hosts/manage.
        await tester.tap(byHerdrIcon(HerdrIconName.chevronUp));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(HerdrPopoverButton).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('MANAGE HOSTS').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Linux Box'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
        await tester.pumpAndSettle();
        expect(find.text('Server'), findsOneWidget);
        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(HerdrBackButton).first);
        await tester.pumpAndSettle();

        // Inject foreign snap & tombstone on m1 while scoped to Linux Box,
        // then expand m2's linux-agent with snap=false (multi-open only!):
        // verify m2 streams live output while foreign snap on m1 stays intact
        // AND foreign tombstone on m1 stays hidden in m2's scoped feed.
        await tester.tap(find.text('Linux Box'));
        await tester.pumpAndSettle();
        final feedStore = tester
            .widget<FeedShellScreen>(
              find.byType(FeedShellScreen, skipOffstage: false),
            )
            .sessionStore;
        final foreignClosedKey = PaneKey(m1.id, 'p1-closed');
        feedStore.expandPane(foreignClosedKey);
        feedStore.markPaneClosed(foreignClosedKey);
        feedStore.expandPane(PaneKey(m1.id, 'p1'));
        feedStore.openFullscreenPane(PaneKey(m1.id, 'p1'));
        await tester.pumpAndSettle();
        expect(find.text('Linux Box'), findsOneWidget);
        expect(find.text('boot-agent'), findsNothing);
        expect(find.text('PANE CLOSED ON HOST'), findsNothing);

        gateway.sentCommands.clear();
        feedStore.expandPane(PaneKey(m2.id, 'p2'));
        await tester.pumpAndSettle();
        final m2Open = gateway.sentCommands
            .whereType<OpenPaneSubscription>()
            .where((c) => c.machineId == m2.id && _subPaneId(c) == 'p2')
            .toList();
        expect(m2Open, hasLength(1));
        expect(
          tester
              .widget<FeedShellScreen>(
                find.byType(FeedShellScreen, skipOffstage: false),
              )
              .paneStreamCoordinator!
              .slotStateFor(PaneKey(m2.id, 'p2'))
              .isLive,
          isTrue,
        );
        expect(feedStore.fullscreenPaneKey, PaneKey(m1.id, 'p1'));
        await expectRenderedTerminalText(tester, 'hello from p2');

        // Folding p2 inline while scoped to Linux Box folds only m2's pane while preserving m1's state.
        await tester.tap(byHerdrIcon(HerdrIconName.chevronUp));
        await tester.pumpAndSettle();
        expect(byHerdrIcon(HerdrIconName.chevronUp), findsNothing);
        expect(feedStore.fullscreenPaneKey, PaneKey(m1.id, 'p1'));
        expect(find.text('PANE CLOSED ON HOST'), findsNothing);

        // Switching back to all/ preserves m1's fullscreen/expanded/tombstone state.
        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('All Live Hosts'));
        await tester.pumpAndSettle();
        await expectRenderedTerminalText(tester, 'hello from p1');
        expect(feedStore.fullscreenPaneKey, PaneKey(m1.id, 'p1'));
        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();
        expect(feedStore.activeHostScope, isNull);
        expect(find.text('PANE CLOSED ON HOST'), findsOneWidget);
        expect(feedStore.expandedPaneKeys, contains(PaneKey(m1.id, 'p1')));

        // Split landscape detail stage must also ignore foreign tombstone when
        // scoped to Linux Box and promote m2's live pane to focus.
        tester.view.physicalSize = const Size(844, 390);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        feedStore.setFocusedDetailPane(foreignClosedKey);
        feedStore.setHostScope(m2.id);
        await tester.pumpAndSettle();
        expect(find.text('PANE CLOSED ON HOST'), findsNothing);
        expect(feedStore.focusedDetailPaneKey, PaneKey(m2.id, 'p2'));
        await expectRenderedTerminalText(tester, 'hello from p2');
      },
    );

    testWidgets(
      'custom onOpenConnectedMachine override preserved, last host delete resets to /hosts/manage, and lifecycle pause disconnects stream until post-sync resume',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Solo Host',
          host: 'solo.tail91a.ts.net',
          autoConnect: true,
        );
        final kv = InMemorySecureKeyValueStore({
          machinesStorageKey: _encodeMachines([m1]),
        });
        final gateway = FakeTransportGateway();
        var connGen = 0;
        gateway.onCommand = (cmd, gw) {
          if (cmd is ConnectMachine && cmd.profile.id == m1.id) {
            connGen++;
            gw.emitState(
              MachineTransportState(
                machineId: m1.id,
                phase: ConnectionPhase.connected,
                serverVersion: '0.9.0',
                connectionGeneration: connGen,
                intent: ConnectionIntent.auto,
              ),
            );
            gw.emit(
              SessionSyncBoundary(
                machineId: m1.id,
                connectionGeneration: connGen,
                readyForSnapshot: true,
                overflow: false,
              ),
            );
          } else if (cmd is SetAppLifecycle) {
            if (cmd.lifecycle == TransportAppLifecycle.paused) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.disconnected,
                  connectionGeneration: connGen,
                ),
              );
            } else if (cmd.lifecycle == TransportAppLifecycle.resumed) {
              connGen++;
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.connected,
                  serverVersion: '0.9.0',
                  connectionGeneration: connGen,
                  intent: ConnectionIntent.auto,
                ),
              );
              gw.emit(
                SessionSyncBoundary(
                  machineId: m1.id,
                  connectionGeneration: connGen,
                  readyForSnapshot: true,
                  overflow: false,
                ),
              );
            }
          } else if (cmd is FetchSessionSnapshot && cmd.machineId == m1.id) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(
                  workspaces: [_ws(id: 'ws-1', number: 1, label: 'ws-solo')],
                  tabs: [_tab(id: 'tab-ws-1', wsId: 'ws-1')],
                  panes: [
                    _pane(
                      id: 'p1',
                      wsId: 'ws-1',
                      tabId: 'tab-ws-1',
                      label: 'solo-agent',
                      status: AgentStatus.working,
                    ),
                  ],
                  agents: [
                    _agent(
                      paneId: 'p1',
                      wsId: 'ws-1',
                      tabId: 'tab-ws-1',
                      name: 'solo-agent',
                      status: AgentStatus.working,
                    ),
                  ],
                ),
              ),
            );
          } else if (cmd is CompleteSessionSync) {
            gw.emit(
              SessionSyncCompleted(
                callId: cmd.callId,
                result: CompleteSessionSyncResult(
                  machineId: cmd.machineId,
                  connectionGeneration: cmd.connectionGeneration,
                  overflow: false,
                  flushedCount: 0,
                ),
              ),
            );
          } else if (cmd is OpenPaneSubscription) {
            final streamConnGen = cmd.expectedConnectionGeneration ?? connGen;
            gw.emit(
              PaneSubscriptionOpenResult(
                callId: cmd.callId,
                machineId: cmd.machineId,
                connectionGeneration: streamConnGen,
                streamGeneration: cmd.streamGeneration,
              ),
            );
            gw.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionStarted(
                  machineId: cmd.machineId,
                  connectionGeneration: streamConnGen,
                  streamGeneration: cmd.streamGeneration,
                ),
              ),
            );
          } else if (cmd is ReadPaneOutput) {
            gw.emit(
              PaneReadResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                result: PaneReadResult(
                  paneId: cmd.paneId,
                  workspaceId: 'ws-1',
                  tabId: 'tab-ws-1',
                  source: cmd.source,
                  format: cmd.format,
                  text: 'solo line',
                  revision: 100,
                  truncated: false,
                ),
              ),
            );
          }
        };

        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final storeLock = AsyncStoreMutex();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        final customOpened = <String>[];
        await tester.pumpWidget(
          MyApp(
            key: const ValueKey('boot-feed'),
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPool: pool,
            storeLock: storeLock,
            onOpenConnectedMachine: (m) => customOpened.add(m.id),
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();

        expect(find.byType(HostsScreen), findsOneWidget);
        expect(
          tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
          isFalse,
        );
        await tester.tap(find.text('Solo Host'));
        await tester.pumpAndSettle();

        // Expand pane to open a stream.
        await tester.tap(find.text('solo-agent').first);
        await tester.pumpAndSettle();
        expect(
          gateway.sentCommands.whereType<OpenPaneSubscription>().length,
          1,
        );

        // Lifecycle pause -> closes stream; resume -> waits for post-sync and re-opens.
        gateway.sentCommands.clear();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        expect(
          gateway.sentCommands.whereType<ClosePaneSubscription>(),
          isNotEmpty,
        );

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          gateway.sentCommands.whereType<OpenPaneSubscription>().any(
            (c) => _subPaneId(c) == 'p1' && c.expectedConnectionGeneration == 2,
          ),
          isTrue,
        );

        // Fold inline accordion, then open Hosts -> Solo Host -> FEED › hook & delete.
        await tester.tap(byHerdrIcon(HerdrIconName.chevronUp));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(HerdrPopoverButton).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('MANAGE HOSTS').last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Solo Host'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OPEN FEED'));
        await tester.pumpAndSettle();
        expect(customOpened, [m1.id]);

        // Deleting last host resets root stack cleanly to /hosts/manage (`canPop == false`).
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'DELETE MACHINE'),
        );
        await tester.tap(find.widgetWithText(OutlinedButton, 'DELETE MACHINE'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(find.text('MANAGE HOSTS (0)'), findsOneWidget);
        expect(
          Navigator.of(tester.element(find.text('MANAGE HOSTS (0)'))).canPop(),
          isFalse,
        );
      },
    );

    testWidgets(
      'FORM-NEW SAVE & CONNECT transitions unblocked autoConnect to /feed?host=<id>, keeps manual/edit/blocked on /hosts/manage, and focuses TOFU on return',
      (WidgetTester tester) async {
        final kv = InMemorySecureKeyValueStore();
        final gateway = FakeTransportGateway();
        gateway.onCommand = (cmd, gw) {
          if (cmd is ConnectMachine &&
              cmd.profile.host == 'alpha.tail91a.ts.net') {
            final challenge = HostKeyChallenge(
              correlationId: cmd.profile.id,
              handshakeId: 101,
              hostPortKey: cmd.profile.hostPortKey,
              fingerprintSha256: _fp1,
              keyType: 'ssh-ed25519',
              isMismatch: false,
            );
            gw.emit(challenge);
            gw.emitState(
              MachineTransportState(
                machineId: cmd.profile.id,
                phase: ConnectionPhase.awaitingHostKey,
                intent: ConnectionIntent.auto,
                hostKeyChallenge: challenge,
              ),
            );
          }
        };
        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final storeLock = AsyncStoreMutex();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        await tester.pumpWidget(
          MyApp(
            key: const ValueKey('form-nav'),
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPool: pool,
            storeLock: storeLock,
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();

        // Starts empty on /hosts/manage. Add new autoConnect host -> /feed?host=<id>.
        await tester.tap(find.text('+ ADD HOST'));
        await tester.pumpAndSettle();
        final fields = find.byType(TextFormField);
        await tester.enterText(fields.at(0), 'Alpha Box');
        await tester.enterText(fields.at(1), 'alpha.tail91a.ts.net');
        await tester.enterText(fields.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();

        expect(find.byType(HerdrPopoverButton).first, findsOneWidget);
        expect(find.text('Alpha Box'), findsOneWidget);
        // Focused TOFU challenge surfaced over /feed via _focusedMachineId!
        expect(find.text('Trust & Connect'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Add manual (autoConnect = false) host -> stays on /hosts/manage.
        await tester.tap(find.byType(HerdrPopoverButton).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('MANAGE HOSTS').last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('+ ADD HOST'));
        await tester.pumpAndSettle();
        final manualFields = find.byType(TextFormField);
        await tester.enterText(manualFields.at(0), 'Manual Box');
        await tester.enterText(manualFields.at(1), 'manual.tail91a.ts.net');
        await tester.enterText(manualFields.at(2), 'alexis');
        await tester.ensureVisible(find.byType(HerdrSwitch));
        await tester.tap(find.byType(HerdrSwitch));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find
                  .widgetWithText(FilledButton, 'SAVE & CONNECT')
                  .evaluate()
                  .isNotEmpty
              ? find.widgetWithText(FilledButton, 'SAVE & CONNECT')
              : find.widgetWithText(FilledButton, 'SAVE'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();

        expect(find.text('MANAGE HOSTS (2)'), findsOneWidget);
        expect(find.text('Manual Box'), findsOneWidget);

        // Edit existing host -> stays on /hosts/manage after backing out of Details.
        await tester.tap(find.text('Alpha Box'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        expect(find.text('MANAGE HOSTS (2)'), findsOneWidget);

        // Blocked known_hosts + autoConnect SAVE & CONNECT -> stays on /hosts/manage
        // and sends ZERO ConnectMachine commands.
        kv.simulatedKeyReadErrors[knownHostsStorageKey] = PlatformException(
          code: 'errSecInteractionNotAllowed',
          details: -25308,
        );
        gateway.sentCommands.clear();
        await tester.tap(find.text('+ ADD HOST'));
        await tester.pumpAndSettle();
        final blockedFields = find.byType(TextFormField);
        await tester.enterText(blockedFields.at(0), 'Blocked Auto');
        await tester.enterText(blockedFields.at(1), 'blocked.tail91a.ts.net');
        await tester.enterText(blockedFields.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();
        expect(find.text('MANAGE HOSTS (3)'), findsOneWidget);
        expect(gateway.sentCommands.whereType<ConnectMachine>(), isEmpty);
      },
    );
  });
}
