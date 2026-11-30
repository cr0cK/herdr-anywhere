import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

final class _CoordFakeGateway implements TransportIsolateGateway {
  final StreamController<TransportEvent> _events =
      StreamController<TransportEvent>.broadcast();
  final List<TransportCommand> sentCommands = <TransportCommand>[];
  bool _terminated = false;

  void Function(TransportCommand command, _CoordFakeGateway gw)? onCommand;

  @override
  Stream<TransportEvent> get events => _events.stream;

  @override
  bool get isTerminated => _terminated;

  void emit(TransportEvent event) {
    if (!_terminated && !_events.isClosed) {
      _events.add(event);
    }
  }

  @override
  void send(TransportCommand command) {
    sentCommands.add(command);
    onCommand?.call(command, this);
  }

  @override
  Future<void> dispose() async {
    _terminated = true;
    await _events.close();
  }
}

final class _MutableMachineSource implements MachineProfileSource {
  _MutableMachineSource(List<MachineProfile> machines)
    : _machines = List<MachineProfile>.from(machines);

  final List<MachineProfile> _machines;
  final List<void Function()> _listeners = <void Function()>[];

  @override
  List<MachineProfile> get machines =>
      List<MachineProfile>.unmodifiable(_machines);

  @override
  MachineProfile? machineById(String machineId) {
    for (final m in _machines) {
      if (m.id == machineId) return m;
    }
    return null;
  }

  @override
  void addListener(void Function() listener) => _listeners.add(listener);

  @override
  void removeListener(void Function() listener) => _listeners.remove(listener);
}

MachineProfile _machine(String id, String name) {
  return MachineProfile(
    id: id,
    name: name,
    host: '$name.tail91a.ts.net',
    port: 22,
    username: 'alexis',
    autoConnect: false,
    createdAt: DateTime.utc(2026, 11, 24),
  );
}

SessionSnapshot _snap(List<String> paneIds, {String wsId = 'ws-1'}) {
  return SessionSnapshot(
    protocol: 22,
    version: '0.9.0',
    workspaces: [
      WorkspaceInfo(
        workspaceId: wsId,
        number: 1,
        label: 'api',
        focused: true,
        paneCount: paneIds.length,
        tabCount: 1,
        activeTabId: 'tab-1',
        agentStatus: AgentStatus.idle,
      ),
    ],
    tabs: [
      TabInfo(
        tabId: 'tab-1',
        workspaceId: wsId,
        number: 1,
        label: 'main',
        focused: true,
        paneCount: paneIds.length,
        agentStatus: AgentStatus.idle,
      ),
    ],
    panes: [
      for (var i = 0; i < paneIds.length; i++)
        PaneInfo(
          paneId: paneIds[i],
          terminalId: 'term-${paneIds[i]}',
          workspaceId: wsId,
          tabId: 'tab-1',
          focused: i == 0,
          agentStatus: AgentStatus.working,
          revision: 10 + i,
          label: 'agent-${paneIds[i]}',
        ),
    ],
    layouts: const [],
    agents: [
      for (var i = 0; i < paneIds.length; i++)
        AgentInfo(
          terminalId: 'term-${paneIds[i]}',
          agentStatus: AgentStatus.working,
          workspaceId: wsId,
          tabId: 'tab-1',
          paneId: paneIds[i],
          focused: i == 0,
          revision: 10 + i,
          agent: 'claude',
        ),
    ],
  );
}

Future<void> _pumpMicrotasks([int rounds = 6]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('PaneStreamCoordinator', () {
    late InMemorySecureKeyValueStore kv;
    late SecureKnownHostRepository khRepo;
    late _CoordFakeGateway gw;
    late TransportPoolController pool;
    late _MutableMachineSource source;
    late DelegatingPaneStreamOwnership ownership;
    late SessionStoreController store;
    late PaneStreamCoordinator coord;

    final m1 = _machine('11111111-1111-4111-8111-111111111111', 'mbp');
    final m2 = _machine('22222222-2222-4222-8222-222222222222', 'linux');

    setUp(() {
      kv = InMemorySecureKeyValueStore();
      khRepo = SecureKnownHostRepository(store: kv);
      gw = _CoordFakeGateway();
      pool = TransportPoolController(knownHostStore: khRepo, gateway: gw);
      source = _MutableMachineSource([m1, m2]);
      ownership = DelegatingPaneStreamOwnership();
      store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
        paneStreamOwnership: ownership,
        snapshotRetryDelay: (_) => Duration.zero,
        overflowRetryDelay: Duration.zero,
      );
      coord = PaneStreamCoordinator(
        sessionStore: store,
        transportPool: pool,
        multiOpenDebounce: const Duration(milliseconds: 20),
      );
      ownership.delegate = coord;
    });

    tearDown(() async {
      await coord.dispose();
      await store.dispose();
      await pool.dispose();
    });

    Future<void> syncLive(
      String machineId,
      int gen,
      SessionSnapshot snapshot, {
      bool autoAckStreams = true,
      Map<String, SessionSnapshot>? overrideSnapshots,
    }) async {
      gw.onCommand = (cmd, gateway) {
        if (cmd is FetchSessionSnapshot) {
          gateway.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: overrideSnapshots?[cmd.machineId] ?? snapshot,
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          gateway.emit(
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
          final streamConnGen =
              cmd.expectedConnectionGeneration ??
              pool.stateFor(cmd.machineId).connectionGeneration;
          gateway.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: streamConnGen,
              streamGeneration: cmd.streamGeneration,
            ),
          );
          if (autoAckStreams) {
            gateway.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionStarted(
                  machineId: cmd.machineId,
                  connectionGeneration: streamConnGen,
                  streamGeneration: cmd.streamGeneration,
                ),
              ),
            );
          }
        }
      };

      gw.emit(
        ConnectionStateChanged(
          MachineTransportState(
            machineId: machineId,
            connectionGeneration: gen,
            phase: ConnectionPhase.connected,
            intent: ConnectionIntent.manualActive,
          ),
        ),
      );
      gw.emit(
        SessionSyncBoundary(
          machineId: machineId,
          connectionGeneration: gen,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
    }

    test('distinguishes pendingAck vs active for hasActiveStatusStream and subscribes with exact standalone Protocol 22 selectors', () async {
      await syncLive(m1.id, 1, _snap(['p1', 'p2']), autoAckStreams: false);

      store.openFullscreenPane(PaneKey(m1.id, 'p1'));
      await _pumpMicrotasks();

      final opens = gw.sentCommands.whereType<OpenPaneSubscription>().toList();
      expect(opens, hasLength(1));
      expect(opens.single.expectedConnectionGeneration, 1);
      expect(opens.single.subscriptions, const [
        PaneAgentStatusChangedSubscription(paneId: 'p1'),
        PaneScrollChangedSubscription(paneId: 'p1'),
      ]);

      // Before PaneSubscriptionStarted: pendingAck is owned, NOT active status stream!
      expect(
        coord.slotStateFor(PaneKey(m1.id, 'p1')).phase,
        PaneStreamPhase.pendingAck,
      );
      expect(
        coord.isOwnedStream(m1.id, 1, opens.single.streamGeneration),
        isTrue,
      );
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isFalse);

      // Emit PaneSubscriptionStarted -> becomes active
      gw.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionStarted(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: opens.single.streamGeneration,
          ),
        ),
      );
      await _pumpMicrotasks();

      expect(
        coord.slotStateFor(PaneKey(m1.id, 'p1')).phase,
        PaneStreamPhase.active,
      );
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isTrue);
    });

    test('uses replacesGeneration on same-host swap and explicit closePaneSubscription on cross-host swap', () async {
      await syncLive(m1.id, 1, _snap(['p1', 'p2', 'p3']));
      await syncLive(m2.id, 1, _snap(['q1', 'q2'], wsId: 'ws-2'));

      coord.setSingleColumnMode(false);
      store.setFocusedDetailPane(PaneKey(m1.id, 'p1'));
      store.setDualRightPane(PaneKey(m1.id, 'p2'));
      await _pumpMicrotasks();

      final summary2 = coord.dualPaneStreamSummary(
        PaneKey(m1.id, 'p1'),
        PaneKey(m1.id, 'p2'),
      );
      expect(summary2.activeCount, 2);
      expect(summary2.anyDegraded, isFalse);

      final p2Gen = coord.slotStateFor(PaneKey(m1.id, 'p2')).streamGeneration!;
      gw.sentCommands.clear();

      // Same-host swap right pane p2 -> p3 uses replacesGeneration!
      store.setDualRightPane(PaneKey(m1.id, 'p3'));
      await _pumpMicrotasks();

      final sameHostOpens = gw.sentCommands
          .whereType<OpenPaneSubscription>()
          .toList();
      expect(sameHostOpens, hasLength(1));
      expect(sameHostOpens.single.machineId, m1.id);
      expect(sameHostOpens.single.replacesGeneration, p2Gen);
      expect(gw.sentCommands.whereType<ClosePaneSubscription>(), isEmpty);

      final p3Gen = coord.slotStateFor(PaneKey(m1.id, 'p3')).streamGeneration!;
      gw.sentCommands.clear();

      // Cross-host swap right pane m1:p3 -> m2:q1 explicitly closes m1:p3 first,
      // and opens on m2 WITHOUT replacesGeneration!
      store.setDualRightPane(PaneKey(m2.id, 'q1'));
      await _pumpMicrotasks();

      final crossCloses = gw.sentCommands
          .whereType<ClosePaneSubscription>()
          .toList();
      final crossOpens = gw.sentCommands
          .whereType<OpenPaneSubscription>()
          .toList();
      expect(crossCloses, hasLength(1));
      expect(crossCloses.single.machineId, m1.id);
      expect(crossCloses.single.streamGeneration, p3Gen);
      expect(crossOpens, hasLength(1));
      expect(crossOpens.single.machineId, m2.id);
      expect(crossOpens.single.replacesGeneration, isNull);
    });

    test('FEED-MULTI-OPEN caps at 2 per machine ranked by visible viewport order debounced 150ms', () async {
      await syncLive(m1.id, 1, _snap(['p1', 'p2', 'p3']));

      store.expandPane(PaneKey(m1.id, 'p1'));
      store.expandPane(PaneKey(m1.id, 'p2'));
      store.expandPane(PaneKey(m1.id, 'p3'));
      await _pumpMicrotasks();

      // Initial expand opens at most 2 on m1 (p1, p2)
      expect(coord.slotStateFor(PaneKey(m1.id, 'p1')).isLive, isTrue);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p2')).isLive, isTrue);
      expect(
        coord.slotStateFor(PaneKey(m1.id, 'p3')).phase,
        PaneStreamPhase.inactive,
      );

      final p1Gen = coord.slotStateFor(PaneKey(m1.id, 'p1')).streamGeneration!;
      gw.sentCommands.clear();

      // Scroll shifts visibility ranking to [p3, p2, p1] -> debounced before switching
      coord.setMultiOpenVisibleTargets([
        PaneKey(m1.id, 'p3'),
        PaneKey(m1.id, 'p2'),
        PaneKey(m1.id, 'p1'),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(gw.sentCommands.whereType<OpenPaneSubscription>(), isEmpty);

      // After debounce elapses, p3 replaces p1 via replacesGeneration
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _pumpMicrotasks();

      final opens = gw.sentCommands.whereType<OpenPaneSubscription>().toList();
      expect(opens, hasLength(1));
      expect(opens.single.replacesGeneration, p1Gen);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p3')).isLive, isTrue);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p2')).isLive, isTrue);
      expect(
        coord.slotStateFor(PaneKey(m1.id, 'p1')).phase,
        PaneStreamPhase.inactive,
      );
    });

    test('pane_moved keeps stream when previousPaneId == pane.paneId and replaces via replacesGeneration when ID changes', () async {
      await syncLive(m1.id, 1, _snap(['p1', 'p2']));
      store.openFullscreenPane(PaneKey(m1.id, 'p1'));
      await _pumpMicrotasks();
      final initialGen = coord
          .slotStateFor(PaneKey(m1.id, 'p1'))
          .streamGeneration!;
      gw.sentCommands.clear();

      // Same paneId move -> keeps existing stream untouched
      gw.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 'tab-1',
              pane: PaneInfo(
                paneId: 'p1',
                terminalId: 'term-p1',
                workspaceId: 'ws-1',
                tabId: 'tab-1',
                focused: true,
                agentStatus: AgentStatus.working,
                revision: 20,
                label: 'agent-p1',
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(gw.sentCommands.whereType<OpenPaneSubscription>(), isEmpty);
      expect(
        coord.slotStateFor(PaneKey(m1.id, 'p1')).streamGeneration,
        initialGen,
      );

      // Changing paneId move (p1 -> p1-new) -> replacesGeneration!
      gw.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 'tab-1',
              pane: PaneInfo(
                paneId: 'p1-new',
                terminalId: 'term-p1',
                workspaceId: 'ws-1',
                tabId: 'tab-1',
                focused: true,
                agentStatus: AgentStatus.working,
                revision: 21,
                label: 'agent-p1',
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();

      final opens = gw.sentCommands.whereType<OpenPaneSubscription>().toList();
      expect(opens, hasLength(1));
      expect(opens.single.replacesGeneration, initialGen);
      expect(opens.single.subscriptions, const [
        PaneAgentStatusChangedSubscription(paneId: 'p1-new'),
        PaneScrollChangedSubscription(paneId: 'p1-new'),
      ]);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p1-new')).isLive, isTrue);
    });

    test('pre-ack not_found error marks STREAM_DEGRADED, runs silent reconcile, and mounts tombstone if confirmed gone', () async {
      await syncLive(m1.id, 1, _snap(['p1']), autoAckStreams: false);
      store.openFullscreenPane(PaneKey(m1.id, 'p1'));
      await _pumpMicrotasks();

      final openCmd = gw.sentCommands.whereType<OpenPaneSubscription>().single;
      final nextSnapshotCompleter = Completer<SessionSnapshot>();
      gw.onCommand = (cmd, gateway) {
        if (cmd is FetchSessionSnapshot) {
          unawaited(
            nextSnapshotCompleter.future.then(
              (s) => gateway.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  snapshot: s,
                ),
              ),
            ),
          );
        }
      };

      // Pre-ack 'not_found' arrives
      gw.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionError(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: openCmd.streamGeneration,
            error: const HerdrRpcError(
              code: 'not_found',
              message: 'Pane not found',
            ),
          ),
        ),
      );
      await _pumpMicrotasks();

      // Marked STREAM_DEGRADED immediately while silent reconcile is in flight
      expect(coord.slotStateFor(PaneKey(m1.id, 'p1')).isDegraded, isTrue);
      expect(store.closedPaneTombstones, isEmpty);

      // Silent reconcile confirms pane p1 is gone -> tombstone mounted!
      nextSnapshotCompleter.complete(_snap([]));
      await _pumpMicrotasks();
      expect(
        store.closedPaneTombstones.containsKey(PaneKey(m1.id, 'p1')),
        isTrue,
      );
    });

    test('lifecycle pause closes all streams immediately and resume waits for syncPhase == live before re-opening', () async {
      await syncLive(m1.id, 1, _snap(['p1']));
      store.openFullscreenPane(PaneKey(m1.id, 'p1'));
      await _pumpMicrotasks();
      expect(coord.slotStateFor(PaneKey(m1.id, 'p1')).isLive, isTrue);
      final gen1Stream = coord
          .slotStateFor(PaneKey(m1.id, 'p1'))
          .streamGeneration!;

      gw.sentCommands.clear();
      coord.setLifecyclePaused(true);
      await _pumpMicrotasks();

      expect(
        gw.sentCommands.whereType<ClosePaneSubscription>().any(
          (c) => c.streamGeneration == gen1Stream,
        ),
        isTrue,
      );
      expect(
        coord.slotStateFor(PaneKey(m1.id, 'p1')).phase,
        PaneStreamPhase.inactive,
      );

      // Transport disconnects on pause
      gw.emit(
        ConnectionStateChanged(
          MachineTransportState(
            machineId: m1.id,
            connectionGeneration: 2,
            phase: ConnectionPhase.disconnected,
            intent: ConnectionIntent.manualActive,
          ),
        ),
      );
      await _pumpMicrotasks();

      // Resume BEFORE syncPhase == live -> must NOT open any stream yet!
      gw.sentCommands.clear();
      coord.setLifecyclePaused(false);
      await _pumpMicrotasks();
      expect(gw.sentCommands.whereType<OpenPaneSubscription>(), isEmpty);

      // Reconnect & sync completes at gen=2 -> stream re-opens with expectedConnectionGeneration=2!
      await syncLive(m1.id, 2, _snap(['p1']));
      final reopened = gw.sentCommands
          .whereType<OpenPaneSubscription>()
          .toList();
      expect(reopened, hasLength(1));
      expect(reopened.single.expectedConnectionGeneration, 2);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p1')).isLive, isTrue);
    });

    test('manual RESYNC retains same-generation active streams & targeted events without leaking slots', () async {
      final snapGate = Completer<SessionSnapshot>();
      await syncLive(m1.id, 1, _snap(['p1', 'p2']));

      store.expandPane(PaneKey(m1.id, 'p1'));
      store.expandPane(PaneKey(m1.id, 'p2'));
      await _pumpMicrotasks();
      expect(coord.slotStateFor(PaneKey(m1.id, 'p1')).isLive, isTrue);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p2')).isLive, isTrue);

      final p1Stream = coord
          .slotStateFor(PaneKey(m1.id, 'p1'))
          .streamGeneration!;
      gw.sentCommands.clear();

      gw.onCommand = (cmd, gateway) {
        if (cmd is FetchSessionSnapshot) {
          unawaited(
            snapGate.future.then(
              (s) => gateway.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  snapshot: s,
                ),
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          gateway.emit(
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

      unawaited(store.resyncMachine(m1.id));
      await _pumpMicrotasks();

      // Same-generation streams stay active and NOT closed during sync!
      expect(gw.sentCommands.whereType<ClosePaneSubscription>(), isEmpty);
      expect(gw.sentCommands.whereType<OpenPaneSubscription>(), isEmpty);
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isTrue);

      // Targeted status change event during resync is still buffered for its live owner.
      gw.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionData(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: p1Stream,
            envelope: SubscriptionEventEnvelope(
              event: SubscriptionEventKind.paneAgentStatusChanged,
              data: PaneAgentStatusChangedSubscriptionEvent(
                paneId: 'p1',
                workspaceId: 'ws-1',
                agentStatus: AgentStatus.blocked,
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();

      snapGate.complete(_snap(['p1', 'p2']));
      await _pumpMicrotasks();

      expect(
        store.stateFor(m1.id)?.snapshot?.paneById('p1')?.agentStatus,
        AgentStatus.blocked,
      );
      expect(coord.slotStateFor(PaneKey(m1.id, 'p1')).isLive, isTrue);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p2')).isLive, isTrue);
      expect(gw.sentCommands.whereType<OpenPaneSubscription>(), isEmpty);
    });

    test('multi-open scroll debounce ignores intervening store change, empty measured viewport opens 0 streams, pane_moved replaces atomically, fold+reopen clears degraded, and route owner guards dispose', () async {
      await syncLive(m1.id, 1, _snap(['p1', 'p2', 'p3']));

      final p1 = PaneKey(m1.id, 'p1');
      final p2 = PaneKey(m1.id, 'p2');
      final p3 = PaneKey(m1.id, 'p3');

      store.expandPane(p1);
      store.expandPane(p2);
      store.expandPane(p3);
      coord.setMultiOpenVisibleTargets([p1, p2], immediate: true);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p1).isLive, isTrue);
      expect(coord.slotStateFor(p2).isLive, isTrue);

      // Scroll during debounce: intervening store update must NOT apply pending ranking early.
      gw.sentCommands.clear();
      coord.setMultiOpenVisibleTargets([p2, p3], immediate: false);
      store.setAgentStatusFilter(AgentStatusFilter.blocked);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p3).phase, PaneStreamPhase.inactive);

      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p3).isLive, isTrue);

      // Measured empty viewport opens 0 streams (no fallback to all expanded keys).
      coord.setMultiOpenVisibleTargets(const [], immediate: true);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p2).phase, PaneStreamPhase.inactive);
      expect(coord.slotStateFor(p3).phase, PaneStreamPhase.inactive);
      store.setAgentStatusFilter(AgentStatusFilter.all);
      await _pumpMicrotasks();

      // Debounced initial empty viewport (`[]`) after fresh expand opens 0 fallback streams.
      store.foldAllPanes();
      await _pumpMicrotasks();
      store.expandPane(p1);
      store.expandPane(p2);
      coord.setMultiOpenVisibleTargets(const [], immediate: false);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p1).phase, PaneStreamPhase.inactive);
      expect(coord.slotStateFor(p2).phase, PaneStreamPhase.inactive);
      store.foldAllPanes();
      await _pumpMicrotasks();
      store.expandPane(p1);
      store.expandPane(p2);
      store.expandPane(p3);

      // Multi-open pane_moved retargets ranking & triggers atomic replacesGeneration.
      coord.setMultiOpenVisibleTargets([p2, p3], immediate: true);
      await _pumpMicrotasks();
      final p3Gen = coord.slotStateFor(p3).streamGeneration!;
      gw.sentCommands.clear();
      gw.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p3',
              previousWorkspaceId: 'ws-1',
              previousTabId: 'tab-1',
              pane: PaneInfo(
                paneId: 'p3-moved',
                terminalId: 'term-p3',
                workspaceId: 'ws-1',
                tabId: 'tab-1',
                focused: false,
                agentStatus: AgentStatus.working,
                revision: 20,
                label: 'agent-p3',
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      final moveOpens = gw.sentCommands
          .whereType<OpenPaneSubscription>()
          .toList();
      expect(moveOpens, hasLength(1));
      expect(moveOpens.single.replacesGeneration, p3Gen);
      expect(coord.slotStateFor(PaneKey(m1.id, 'p3-moved')).isLive, isTrue);

      // Fold + re-expand degraded pane retries stream cleanly.
      gw.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionError(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: coord.slotStateFor(p2).streamGeneration!,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.timeout,
              message: 'lost',
              isRetryable: true,
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p2).isDegraded, isTrue);
      store.foldPane(p2);
      await _pumpMicrotasks();
      gw.sentCommands.clear();
      store.expandPane(p2);
      coord.setMultiOpenVisibleTargets([
        p2,
        PaneKey(m1.id, 'p3-moved'),
      ], immediate: true);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p2).isLive, isTrue);

      // Outgoing route token cannot deactivate new replacement route.
      final oldOwner = Object();
      final newOwner = Object();
      coord.setRouteActive(true, owner: oldOwner);
      coord.setRouteActive(true, owner: newOwner);
      coord.setRouteActive(false, owner: oldOwner);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p2).isLive, isTrue);
    });

    test('delayed pre-ack not_found verifier after retryStream replacement becomes active cannot tombstone live pane', () async {
      await syncLive(m1.id, 1, _snap(['p1']), autoAckStreams: false);

      final verifyReadGate = Completer<PaneReadResult>();
      final p1 = PaneKey(m1.id, 'p1');
      store.openFullscreenPane(p1);
      await _pumpMicrotasks();
      final open1 = gw.sentCommands.whereType<OpenPaneSubscription>().single;

      gw.onCommand = (cmd, gateway) {
        if (cmd is FetchSessionSnapshot) {
          gateway.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snap(['p1']),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          gateway.emit(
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
          unawaited(
            verifyReadGate.future.then(
              (r) => gateway.emit(
                PaneReadResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  result: r,
                ),
              ),
              onError: (Object err) => gateway.emit(
                PaneReadResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  rpcError: err is HerdrRpcError ? err : null,
                ),
              ),
            ),
          );
        } else if (cmd is OpenPaneSubscription) {
          gateway.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: 1,
              streamGeneration: cmd.streamGeneration,
            ),
          );
          gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionStarted(
                machineId: cmd.machineId,
                connectionGeneration: 1,
                streamGeneration: cmd.streamGeneration,
              ),
            ),
          );
        }
      };

      // Pre-ack not_found triggers _verifyPreAckNotFound waiting on verifyReadGate.
      gw.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionError(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: open1.streamGeneration,
            error: const HerdrRpcError(code: 'not_found', message: 'not found'),
          ),
        ),
      );
      await _pumpMicrotasks();

      // User retries stream -> replacement reaches active!
      coord.retryStream(p1);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p1).isLive, isTrue);

      // Delayed pre-ack pane.read returns not_found -> must NOT tombstone live pane!
      verifyReadGate.completeError(
        const HerdrRpcError(code: 'not_found', message: 'stale not found'),
      );
      await _pumpMicrotasks();
      expect(store.closedPaneTombstones.containsKey(p1), isFalse);
    });

    test('openPaneSubscription failure after fold+re-expand does not mark new expansion degraded', () async {
      await syncLive(m1.id, 1, _snap(['p1']), autoAckStreams: false);

      final openGate1 = Completer<void>();
      var openCalls = 0;
      gw.onCommand = (cmd, gateway) {
        if (cmd is OpenPaneSubscription) {
          openCalls++;
          if (openCalls == 1) {
            unawaited(
              openGate1.future.then(
                (_) => gateway.emit(
                  PaneSubscriptionOpenResult(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    connectionGeneration: 1,
                    streamGeneration: cmd.streamGeneration,
                    error: const HerdrTransportError(
                      kind: HerdrTransportErrorKind.timeout,
                      message: 'open failed',
                      isRetryable: true,
                    ),
                  ),
                ),
              ),
            );
          } else {
            gateway.emit(
              PaneSubscriptionOpenResult(
                callId: cmd.callId,
                machineId: cmd.machineId,
                connectionGeneration: 1,
                streamGeneration: cmd.streamGeneration,
              ),
            );
            gateway.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionStarted(
                  machineId: cmd.machineId,
                  connectionGeneration: 1,
                  streamGeneration: cmd.streamGeneration,
                ),
              ),
            );
          }
        }
      };

      final p1 = PaneKey(m1.id, 'p1');
      // Retain split-layout focus while already in portrait single-column mode:
      // the gated open starts from portrait expandPane, so fold + re-expand
      // must still invalidate the stale attempt before open1 fails.
      store.setFocusedDetailPane(p1);
      await _pumpMicrotasks();
      expect(openCalls, 0);

      store.openFullscreenPane(p1);
      await _pumpMicrotasks();
      expect(openCalls, 1);

      // Fold, re-expand, and THEN fail open1 -> must NOT degrade the new expansion!
      store.foldPane(p1);
      await _pumpMicrotasks();
      store.openFullscreenPane(p1);
      await _pumpMicrotasks();
      openGate1.complete();
      await _pumpMicrotasks();
      expect(openCalls, 2);
      expect(coord.slotStateFor(p1).isLive, isTrue);
    });

    test('pre-ack not_found during RESYNC does not poison slot and reopens post-sync', () async {
      await syncLive(m1.id, 1, _snap(['p1']));
      final p1 = PaneKey(m1.id, 'p1');

      final openGate1 = Completer<void>();
      final snapGate = Completer<SessionSnapshot>();
      var openCalls = 0;
      late int firstStreamGen;
      gw.onCommand = (cmd, gateway) {
        if (cmd is OpenPaneSubscription) {
          openCalls++;
          final currentCall = openCalls;
          if (currentCall == 1) {
            firstStreamGen = cmd.streamGeneration;
            unawaited(
              openGate1.future.then((_) {
                gateway.emit(
                  PaneSubscriptionOpenResult(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    connectionGeneration: 1,
                    streamGeneration: cmd.streamGeneration,
                  ),
                );
              }),
            );
          } else {
            gateway.emit(
              PaneSubscriptionOpenResult(
                callId: cmd.callId,
                machineId: cmd.machineId,
                connectionGeneration: 1,
                streamGeneration: cmd.streamGeneration,
              ),
            );
            gateway.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionStarted(
                  machineId: cmd.machineId,
                  connectionGeneration: 1,
                  streamGeneration: cmd.streamGeneration,
                ),
              ),
            );
          }
        } else if (cmd is FetchSessionSnapshot) {
          unawaited(
            snapGate.future.then(
              (s) => gateway.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  snapshot: s,
                ),
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          gateway.emit(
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

      store.openFullscreenPane(p1);
      await _pumpMicrotasks();
      expect(openCalls, 1);

      // Start RESYNC before OpenPaneSubscription completes, then accept the
      // same-generation handle mid-sync and deliver a pre-ack not_found.
      unawaited(store.resyncMachine(m1.id));
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)!.syncPhase, SessionSyncPhase.syncing);

      openGate1.complete();
      await _pumpMicrotasks();

      gw.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionError(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: firstStreamGen,
            error: const HerdrRpcError(code: 'not_found', message: 'not found'),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p1).isDegraded, isFalse);

      // Complete RESYNC with p1 still present -> fresh stream opens cleanly.
      snapGate.complete(_snap(['p1']));
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)!.syncPhase, SessionSyncPhase.live);
      expect(openCalls, 2);
      expect(coord.slotStateFor(p1).isLive, isTrue);
    });

    test('requireViewportMeasurement + activeFeedScope block unmeasured off-screen and workspace/filter-excluded slots on Fullscreen exit', () async {
      final snap = SessionSnapshot(
        protocol: 22,
        version: '0.9.0',
        workspaces: [
          WorkspaceInfo(
            workspaceId: 'ws-1',
            number: 1,
            label: 'api',
            focused: true,
            paneCount: 3,
            tabCount: 1,
            activeTabId: 't1',
            agentStatus: AgentStatus.blocked,
          ),
          WorkspaceInfo(
            workspaceId: 'ws-2',
            number: 2,
            label: 'mob',
            focused: false,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 't2',
            agentStatus: AgentStatus.blocked,
          ),
        ],
        tabs: const [
          TabInfo(
            tabId: 't1',
            workspaceId: 'ws-1',
            number: 1,
            label: 't1',
            focused: true,
            paneCount: 3,
            agentStatus: AgentStatus.blocked,
          ),
          TabInfo(
            tabId: 't2',
            workspaceId: 'ws-2',
            number: 2,
            label: 't2',
            focused: false,
            paneCount: 1,
            agentStatus: AgentStatus.blocked,
          ),
        ],
        panes: [
          PaneInfo(
            paneId: 'p1',
            terminalId: 'term-p1',
            workspaceId: 'ws-1',
            tabId: 't1',
            focused: true,
            revision: 1,
            label: 'p1',
            agentStatus: AgentStatus.blocked,
          ),
          PaneInfo(
            paneId: 'p2',
            terminalId: 'term-p2',
            workspaceId: 'ws-1',
            tabId: 't1',
            focused: false,
            revision: 1,
            label: 'p2',
            agentStatus: AgentStatus.working,
          ),
          PaneInfo(
            paneId: 'p3',
            terminalId: 'term-p3',
            workspaceId: 'ws-2',
            tabId: 't2',
            focused: false,
            revision: 1,
            label: 'p3',
            agentStatus: AgentStatus.blocked,
          ),
          PaneInfo(
            paneId: 'p4',
            terminalId: 'term-p4',
            workspaceId: 'ws-1',
            tabId: 't1',
            focused: false,
            revision: 1,
            label: 'p4',
            agentStatus: AgentStatus.blocked,
          ),
        ],
        layouts: const [],
        agents: [
          AgentInfo(
            paneId: 'p1',
            terminalId: 'term-p1',
            workspaceId: 'ws-1',
            tabId: 't1',
            focused: true,
            revision: 1,
            agent: 'claude',
            agentStatus: AgentStatus.blocked,
          ),
          AgentInfo(
            paneId: 'p2',
            terminalId: 'term-p2',
            workspaceId: 'ws-1',
            tabId: 't1',
            focused: false,
            revision: 1,
            agent: 'codex',
            agentStatus: AgentStatus.working,
          ),
          AgentInfo(
            paneId: 'p3',
            terminalId: 'term-p3',
            workspaceId: 'ws-2',
            tabId: 't2',
            focused: false,
            revision: 1,
            agent: 'claude',
            agentStatus: AgentStatus.blocked,
          ),
          AgentInfo(
            paneId: 'p4',
            terminalId: 'term-p4',
            workspaceId: 'ws-1',
            tabId: 't1',
            focused: false,
            revision: 1,
            agent: 'claude',
            agentStatus: AgentStatus.blocked,
          ),
        ],
        focusedWorkspaceId: 'ws-1',
        focusedTabId: 't1',
        focusedPaneId: 'p1',
      );

      await syncLive(m1.id, 1, snap);
      coord.setRequireViewportMeasurement(true);

      final p1 = PaneKey(m1.id, 'p1');
      final p2 = PaneKey(m1.id, 'p2');
      final p3 = PaneKey(m1.id, 'p3');
      final p4 = PaneKey(m1.id, 'p4');
      store.expandPane(p1);
      store.expandPane(p2);
      store.expandPane(p3);
      store.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));
      store.setAgentStatusFilter(AgentStatusFilter.blocked);
      store.openFullscreenPane(p4);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p4).isLive, isTrue);

      // Exit Fullscreen: p1 matches BOTH ws-1 AND BLK, yet with requireViewportMeasurement
      // enabled it does not open before setMultiOpenVisibleTargets runs!
      gw.sentCommands.clear();
      store.setFullscreenPane(null);
      await _pumpMicrotasks();
      expect(gw.sentCommands.whereType<OpenPaneSubscription>(), isEmpty);
      expect(coord.slotStateFor(p1).isLive, isFalse);

      // p2 (ws-1, working) fails BLK filter; p3 (ws-2, blocked) matches BLK and
      // is rejected strictly by ws-1 workspace check -> neither opens!
      coord.setMultiOpenVisibleTargets([p2, p3], immediate: true);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p2).isLive, isFalse);
      expect(coord.slotStateFor(p3).isLive, isFalse);

      // Reporting p1 now opens only p1!
      coord.setMultiOpenVisibleTargets([p2, p3, p1], immediate: true);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p2).isLive, isFalse);
      expect(coord.slotStateFor(p3).isLive, isFalse);
      expect(coord.slotStateFor(p1).isLive, isTrue);
    });

    test('Fullscreen entry synchronously revokes outgoing accordions during held opens and manual RESYNC', () async {
      await syncLive(m1.id, 1, _snap(['p1', 'p2', 'p3']));

      final p1 = PaneKey(m1.id, 'p1');
      final p2 = PaneKey(m1.id, 'p2');
      final p3 = PaneKey(m1.id, 'p3');

      // Hold OpenPaneSubscription for p3 + track command ordering.
      store.expandPane(p1);
      store.expandPane(p2);
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p1).isLive, isTrue);
      expect(coord.slotStateFor(p2).isLive, isTrue);

      gw.sentCommands.clear();
      final p3OpenGate = Completer<void>();
      gw.onCommand = (cmd, gateway) {
        if (cmd is OpenPaneSubscription) {
          final targetId =
              (cmd.subscriptions.first.toJson()['pane_id'] as String?) ?? '';
          if (targetId == 'p3') {
            unawaited(
              p3OpenGate.future.then((_) {
                gateway.emit(
                  PaneSubscriptionOpenResult(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    connectionGeneration: 1,
                    streamGeneration: cmd.streamGeneration,
                  ),
                );
                gateway.emit(
                  PaneSubscriptionEventNotification(
                    PaneSubscriptionStarted(
                      machineId: cmd.machineId,
                      connectionGeneration: 1,
                      streamGeneration: cmd.streamGeneration,
                    ),
                  ),
                );
              }),
            );
            return;
          }
          gateway.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: 1,
              streamGeneration: cmd.streamGeneration,
            ),
          );
          gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionStarted(
                machineId: cmd.machineId,
                connectionGeneration: 1,
                streamGeneration: cmd.streamGeneration,
              ),
            ),
          );
        } else if (cmd is FetchSessionSnapshot) {
          // Hold manual RESYNC snapshot separately when needed.
        }
      };

      // Entering Fullscreen on p3 closes p2 BEFORE dispatching open(p3), AND removes p1 immediately from local slots
      // WITHOUT emitting an intermediate notification where p1 or p2 still report active ownership!
      var observedPartialActiveDuringTransition = false;
      void checkAtomicRevokeListener() {
        if (coord.hasActiveStatusStream(m1.id, 1, 'p1') ||
            coord.hasActiveStatusStream(m1.id, 1, 'p2')) {
          observedPartialActiveDuringTransition = true;
        }
      }

      coord.addListener(checkAtomicRevokeListener);
      store.openFullscreenPane(p3);
      coord.removeListener(checkAtomicRevokeListener);
      expect(observedPartialActiveDuringTransition, isFalse);
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isFalse);
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p2'), isFalse);
      final closeIdx = gw.sentCommands.indexWhere(
        (c) => c is ClosePaneSubscription,
      );
      final openIdx = gw.sentCommands.indexWhere(
        (c) => c is OpenPaneSubscription,
      );
      expect(closeIdx, isNonNegative);
      expect(openIdx, greaterThan(closeIdx));

      p3OpenGate.complete();
      await _pumpMicrotasks();
      expect(coord.slotStateFor(p3).isLive, isTrue);

      // Start with p1 active + expand p2 while holding OpenPaneSubscription(p2), then enter Fullscreen(p3)
      // mid-await -> p1's exact ClosePaneSubscription is dispatched synchronously BEFORE p2OpenGate resolves!
      store.setFullscreenPane(null);
      store.foldAllPanes();
      await _pumpMicrotasks();

      gw.onCommand = (cmd, gateway) {
        if (cmd is OpenPaneSubscription) {
          gateway.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: 1,
              streamGeneration: cmd.streamGeneration,
            ),
          );
          gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionStarted(
                machineId: cmd.machineId,
                connectionGeneration: 1,
                streamGeneration: cmd.streamGeneration,
              ),
            ),
          );
        }
      };
      store.expandPane(p1);
      await _pumpMicrotasks();
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isTrue);
      final p1StreamGen = coord.slotStateFor(p1).streamGeneration!;

      final p2OpenGate = Completer<void>();
      gw.sentCommands.clear();
      gw.onCommand = (cmd, gateway) {
        if (cmd is OpenPaneSubscription) {
          final targetId =
              (cmd.subscriptions.first.toJson()['pane_id'] as String?) ?? '';
          if (targetId == 'p2') {
            unawaited(
              p2OpenGate.future.then((_) {
                gateway.emit(
                  PaneSubscriptionOpenResult(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    connectionGeneration: 1,
                    streamGeneration: cmd.streamGeneration,
                  ),
                );
                gateway.emit(
                  PaneSubscriptionEventNotification(
                    PaneSubscriptionStarted(
                      machineId: cmd.machineId,
                      connectionGeneration: 1,
                      streamGeneration: cmd.streamGeneration,
                    ),
                  ),
                );
              }),
            );
            return;
          }
          gateway.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: 1,
              streamGeneration: cmd.streamGeneration,
            ),
          );
          gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionStarted(
                machineId: cmd.machineId,
                connectionGeneration: 1,
                streamGeneration: cmd.streamGeneration,
              ),
            ),
          );
        }
      };
      store.expandPane(p2);
      gw.sentCommands.clear();
      store.openFullscreenPane(p3);
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isFalse);
      expect(
        gw.sentCommands.whereType<ClosePaneSubscription>().any(
          (c) => c.streamGeneration == p1StreamGen,
        ),
        isTrue,
      );
      p2OpenGate.complete();
      await _pumpMicrotasks();

      // Re-establish [p1, p2], start manual RESYNC, then open Fullscreen(p1) mid-RESYNC ->
      // p2 is dropped synchronously during RESYNC while p1 stays retained!
      store.expandPane(p1);
      store.expandPane(p2);
      store.setFullscreenPane(null);
      await _pumpMicrotasks();
      final resyncSnapGate = Completer<SessionSnapshot>();
      gw.onCommand = (cmd, gateway) {
        if (cmd is FetchSessionSnapshot) {
          unawaited(
            resyncSnapGate.future.then(
              (s) => gateway.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  snapshot: s,
                ),
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          gateway.emit(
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
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isTrue);
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p2'), isTrue);
      unawaited(store.resyncMachine(m1.id));
      store.openFullscreenPane(p1);
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p1'), isTrue);
      expect(coord.hasActiveStatusStream(m1.id, 1, 'p2'), isFalse);
      resyncSnapGate.complete(_snap(['p1', 'p2', 'p3']));
      await _pumpMicrotasks();

      // With p1 active + p2 degraded, entering Agent-to-Shell Fullscreen AND changing host scope
      // BOTH prune `p2`'s degraded slot cleanly inside the reconcile batch so listeners NEVER observe [true, false] on p1:
      store.foldAllPanes();
      store.setFullscreenPane(null);
      await syncLive(m1.id, 2, _snap(['p1', 'p2', 'p3']));
      final q1ShellSnap = SessionSnapshot(
        protocol: 22,
        version: '0.9.0',
        workspaces: [
          WorkspaceInfo(
            workspaceId: 'ws-q',
            number: 1,
            label: 'sh',
            focused: true,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 'tab-q',
            agentStatus: AgentStatus.idle,
          ),
        ],
        tabs: [
          const TabInfo(
            tabId: 'tab-q',
            workspaceId: 'ws-q',
            number: 1,
            label: 'zsh',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.idle,
          ),
        ],
        panes: [
          PaneInfo(
            paneId: 'q1',
            terminalId: 'term-q1',
            workspaceId: 'ws-q',
            tabId: 'tab-q',
            focused: true,
            agentStatus: AgentStatus.idle,
            revision: 10,
            label: 'zsh',
          ),
        ],
        layouts: const [],
        agents: const [],
        focusedWorkspaceId: 'ws-q',
        focusedTabId: 'tab-q',
        focusedPaneId: 'q1',
      );
      await syncLive(m2.id, 1, q1ShellSnap);
      await _pumpMicrotasks();

      gw.onCommand = (cmd, gateway) {
        if (cmd is OpenPaneSubscription) {
          final targetId =
              (cmd.subscriptions.first.toJson()['pane_id'] as String?) ?? '';
          gateway.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: cmd.machineId == m1.id ? 2 : 1,
              streamGeneration: cmd.streamGeneration,
            ),
          );
          if (targetId == 'p2') {
            gateway.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionError(
                  machineId: cmd.machineId,
                  connectionGeneration: 2,
                  streamGeneration: cmd.streamGeneration,
                  error: const HerdrTransportError(
                    kind: HerdrTransportErrorKind.timeout,
                    message: 'lost',
                    isRetryable: true,
                  ),
                ),
              ),
            );
          } else {
            gateway.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionStarted(
                  machineId: cmd.machineId,
                  connectionGeneration: cmd.machineId == m1.id ? 2 : 1,
                  streamGeneration: cmd.streamGeneration,
                ),
              ),
            );
          }
        }
      };

      // Case A: Agent-to-Shell Fullscreen switch prunes p2 and revokes p1 atomically:
      store.expandPane(p1);
      store.expandPane(p2);
      await _pumpMicrotasks();
      expect(coord.hasActiveStatusStream(m1.id, 2, 'p1'), isTrue);
      expect(coord.slotStateFor(p2).isDegraded, isTrue);

      final p1ObservedShellSwitch = <bool>[];
      final p2ObservedShellSwitch = <PaneStreamPhase>[];
      void recordP1ShellSwitch() {
        p1ObservedShellSwitch.add(coord.hasActiveStatusStream(m1.id, 2, 'p1'));
        p2ObservedShellSwitch.add(coord.slotStateFor(p2).phase);
      }

      coord.addListener(recordP1ShellSwitch);
      store.openFullscreenPane(PaneKey(m2.id, 'q1'));
      coord.removeListener(recordP1ShellSwitch);
      expect(coord.slotStateFor(p2).isDegraded, isFalse);
      expect(p1ObservedShellSwitch, equals([false]));
      expect(p2ObservedShellSwitch, equals([PaneStreamPhase.inactive]));
      await _pumpMicrotasks();

      // Case B: Explicit host-scope change (`all` -> `m2`) prunes p2 and revokes p1 atomically:
      store.setFullscreenPane(null);
      store.setEntityView(FeedEntityView.agents);
      await _pumpMicrotasks();
      expect(coord.hasActiveStatusStream(m1.id, 2, 'p1'), isTrue);
      expect(coord.slotStateFor(p2).isDegraded, isTrue);

      final p1ObservedHostSwitch = <bool>[];
      final p2ObservedHostSwitch = <PaneStreamPhase>[];
      void recordP1HostSwitch() {
        p1ObservedHostSwitch.add(coord.hasActiveStatusStream(m1.id, 2, 'p1'));
        p2ObservedHostSwitch.add(coord.slotStateFor(p2).phase);
      }

      coord.addListener(recordP1HostSwitch);
      store.setHostScope(m2.id);
      coord.removeListener(recordP1HostSwitch);
      expect(coord.slotStateFor(p2).isDegraded, isFalse);
      expect(p1ObservedHostSwitch, equals([false]));
      expect(p2ObservedHostSwitch, equals([PaneStreamPhase.inactive]));
      await _pumpMicrotasks();
    });
  });
}
