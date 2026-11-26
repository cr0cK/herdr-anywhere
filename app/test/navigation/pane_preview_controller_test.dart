import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/navigation/pane_preview_controller.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

final class _PreviewFakeGateway implements TransportIsolateGateway {
  final StreamController<TransportEvent> _events =
      StreamController<TransportEvent>.broadcast();
  final List<TransportCommand> sentCommands = <TransportCommand>[];
  bool _terminated = false;

  void Function(TransportCommand command, _PreviewFakeGateway gw)? onCommand;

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

final class _StaticMachineSource implements MachineProfileSource {
  _StaticMachineSource(this.machines);

  @override
  final List<MachineProfile> machines;

  @override
  MachineProfile? machineById(String machineId) {
    for (final m in machines) {
      if (m.id == machineId) return m;
    }
    return null;
  }

  @override
  void addListener(void Function() listener) {}

  @override
  void removeListener(void Function() listener) {}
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

SessionSnapshot _snap({String paneId = 'p1', int revision = 10}) {
  return SessionSnapshot(
    protocol: 22,
    version: '0.9.0',
    workspaces: [
      WorkspaceInfo(
        workspaceId: 'ws-1',
        number: 1,
        label: 'api',
        focused: true,
        paneCount: 1,
        tabCount: 1,
        activeTabId: 'tab-1',
        agentStatus: AgentStatus.working,
      ),
    ],
    tabs: const [
      TabInfo(
        tabId: 'tab-1',
        workspaceId: 'ws-1',
        number: 1,
        label: 'main',
        focused: true,
        paneCount: 1,
        agentStatus: AgentStatus.working,
      ),
    ],
    panes: [
      PaneInfo(
        paneId: paneId,
        terminalId: 'term-$paneId',
        workspaceId: 'ws-1',
        tabId: 'tab-1',
        focused: true,
        agentStatus: AgentStatus.working,
        revision: revision,
        label: 'claude-1',
      ),
    ],
    layouts: const [],
    agents: const [],
  );
}

Future<void> _pumpMicrotasks([int rounds = 6]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('PanePreviewController', () {
    late InMemorySecureKeyValueStore kv;
    late SecureKnownHostRepository khRepo;
    late _PreviewFakeGateway gw;
    late TransportPoolController pool;
    late _StaticMachineSource source;
    late DelegatingPaneStreamOwnership ownership;
    late SessionStoreController store;
    late PaneStreamCoordinator streamCoord;
    late PanePreviewController preview;

    final m1 = _machine('11111111-1111-4111-8111-111111111111', 'mbp');

    setUp(() {
      kv = InMemorySecureKeyValueStore();
      khRepo = SecureKnownHostRepository(store: kv);
      gw = _PreviewFakeGateway();
      pool = TransportPoolController(knownHostStore: khRepo, gateway: gw);
      source = _StaticMachineSource([m1]);
      ownership = DelegatingPaneStreamOwnership();
      store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
        paneStreamOwnership: ownership,
        snapshotRetryDelay: (_) => Duration.zero,
        overflowRetryDelay: Duration.zero,
      );
      streamCoord = PaneStreamCoordinator(
        sessionStore: store,
        transportPool: pool,
      );
      ownership.delegate = streamCoord;
      preview = PanePreviewController(
        sessionStore: store,
        transportPool: pool,
        paneStreamCoordinator: streamCoord,
        debounceDuration: const Duration(milliseconds: 25),
        refreshInterval: const Duration(milliseconds: 70),
      );
    });

    tearDown(() async {
      await preview.dispose();
      await streamCoord.dispose();
      await store.dispose();
      await pool.dispose();
    });

    Future<void> syncLive({int gen = 1, String paneId = 'p1'}) async {
      gw.onCommand = (cmd, gateway) {
        if (cmd is FetchSessionSnapshot) {
          gateway.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snap(paneId: paneId),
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
          gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionStarted(
                machineId: cmd.machineId,
                connectionGeneration: streamConnGen,
                streamGeneration: cmd.streamGeneration,
              ),
            ),
          );
        } else if (cmd is ReadPaneOutput) {
          gateway.emit(
            PaneReadResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              result: PaneReadResult(
                paneId: cmd.paneId,
                workspaceId: 'ws-1',
                tabId: 'tab-1',
                source: cmd.source,
                format: cmd.format,
                text: 'output-${cmd.paneId}',
                revision: 10,
                truncated: false,
              ),
            ),
          );
        }
      };

      gw.emit(
        ConnectionStateChanged(
          MachineTransportState(
            machineId: m1.id,
            connectionGeneration: gen,
            phase: ConnectionPhase.connected,
            intent: ConnectionIntent.manualActive,
          ),
        ),
      );
      gw.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: gen,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
    }

    test('discards late readPaneOutput resolution when previewMountToken changes on fold + re-expand', () async {
      await syncLive();
      final delayedReadCompleter = Completer<PaneReadResult>();
      var readCount = 0;

      gw.onCommand = (cmd, gateway) {
        if (cmd is ReadPaneOutput) {
          readCount++;
          if (readCount == 1) {
            unawaited(
              delayedReadCompleter.future.then(
                (r) => gateway.emit(
                  PaneReadResponse(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    result: r,
                  ),
                ),
              ),
            );
          } else {
            gateway.emit(
              PaneReadResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                result: const PaneReadResult(
                  paneId: 'p1',
                  workspaceId: 'ws-1',
                  tabId: 'tab-1',
                  source: ReadSource.recentUnwrapped,
                  format: ReadFormat.text,
                  text: 'fresh-second-mount',
                  revision: 20,
                  truncated: false,
                ),
              ),
            );
          }
        }
      };

      final key = PaneKey(m1.id, 'p1');
      store.expandPane(key, snap: true);
      preview.setVisiblePanes({key});
      await _pumpMicrotasks();
      expect(readCount, 1);

      // Fold and immediately re-expand before first read completes: single-flight
      // keeps only 1 outstanding RPC per (machineId, paneId), and dispatches
      // the new mount's read as soon as the first settles while discarding stale result.
      store.foldPane(key);
      preview.setVisiblePanes({});
      await _pumpMicrotasks();

      store.expandPane(key, snap: true);
      preview.setVisiblePanes({key});
      await _pumpMicrotasks();
      expect(readCount, 1);

      // Late completion of first mount's read must be discarded, and triggers
      // the new mount's queued fetch immediately!
      delayedReadCompleter.complete(
        const PaneReadResult(
          paneId: 'p1',
          workspaceId: 'ws-1',
          tabId: 'tab-1',
          source: ReadSource.recentUnwrapped,
          format: ReadFormat.text,
          text: 'stale-first-mount',
          revision: 5,
          truncated: false,
        ),
      );
      await _pumpMicrotasks();
      expect(readCount, 2);
      expect(preview.stateFor(key).lastValidResult?.text, 'fresh-second-mount');
    });

    test('enforces single-flight 2s cadence, pauses off-screen or when paneBodyBuilder != null, and coalesces 500ms event triggers', () async {
      await syncLive();
      final inFlightGates = <Completer<PaneReadResult>>[];

      gw.onCommand = (cmd, gateway) {
        if (cmd is ReadPaneOutput) {
          final c = Completer<PaneReadResult>();
          inFlightGates.add(c);
          unawaited(
            c.future.then(
              (r) => gateway.emit(
                PaneReadResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  result: r,
                ),
              ),
            ),
          );
        }
      };

      final key = PaneKey(m1.id, 'p1');
      store.expandPane(key, snap: true);
      preview.setVisiblePanes({key});
      await _pumpMicrotasks();
      expect(inFlightGates, hasLength(1));

      // While 1st read is in-flight, waiting past refreshInterval does NOT launch a 2nd concurrent read!
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(inFlightGates, hasLength(1));

      // Settle 1st read -> schedules next periodic read after refreshInterval
      inFlightGates[0].complete(
        const PaneReadResult(
          paneId: 'p1',
          workspaceId: 'ws-1',
          tabId: 'tab-1',
          source: ReadSource.recentUnwrapped,
          format: ReadFormat.text,
          text: 'r1',
          revision: 10,
          truncated: false,
        ),
      );
      await _pumpMicrotasks();

      // Revision increment event schedules debounced trigger BEFORE refreshInterval
      gw.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.paneOutputChanged,
            data: PaneOutputChangedEvent(
              paneId: 'p1',
              workspaceId: 'ws-1',
              revision: 11,
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await _pumpMicrotasks();
      expect(inFlightGates, hasLength(2));

      inFlightGates[1].complete(
        const PaneReadResult(
          paneId: 'p1',
          workspaceId: 'ws-1',
          tabId: 'tab-1',
          source: ReadSource.recentUnwrapped,
          format: ReadFormat.text,
          text: 'r2',
          revision: 11,
          truncated: false,
        ),
      );
      await _pumpMicrotasks();
      expect(preview.stateFor(key).lastValidResult?.text, 'r2');

      // Switching to standaloneEnabled = false (paneBodyBuilder != null) cancels periodic refreshes
      preview.setStandaloneEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 95));
      expect(inFlightGates, hasLength(2));

      // Re-enabling standaloneEnabled + making off-screen (empty visiblePanes) stays paused
      preview.setStandaloneEnabled(true);
      preview.setVisiblePanes({});
      await Future<void>.delayed(const Duration(milliseconds: 95));
      expect(inFlightGates, hasLength(2));
    });

    test('retains last valid text on PreviewParseError and marks pane closed on pane_not_found / not_found', () async {
      await syncLive();
      var mode = 'ok';

      gw.onCommand = (cmd, gateway) {
        if (cmd is ReadPaneOutput) {
          if (mode == 'ok') {
            gateway.emit(
              PaneReadResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                result: const PaneReadResult(
                  paneId: 'p1',
                  workspaceId: 'ws-1',
                  tabId: 'tab-1',
                  source: ReadSource.recentUnwrapped,
                  format: ReadFormat.text,
                  text: 'cached-good-line',
                  revision: 10,
                  truncated: false,
                ),
              ),
            );
          } else if (mode == 'parseError') {
            gateway.emit(
              PaneReadResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                parseError: const PreviewParseError('bad field'),
              ),
            );
          } else if (mode == 'notFound') {
            gateway.emit(
              PaneReadResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                rpcError: const HerdrRpcError(
                  code: 'pane_not_found',
                  message: 'Gone',
                ),
              ),
            );
          }
        }
      };

      final key = PaneKey(m1.id, 'p1');
      store.expandPane(key, snap: true);
      preview.setVisiblePanes({key});
      await _pumpMicrotasks();
      expect(preview.stateFor(key).lastValidResult?.text, 'cached-good-line');
      expect(preview.stateFor(key).hasParseError, isFalse);

      // Parse error retains cached output
      mode = 'parseError';
      preview.refresh(key);
      await _pumpMicrotasks();
      expect(preview.stateFor(key).hasParseError, isTrue);
      expect(preview.stateFor(key).lastValidResult?.text, 'cached-good-line');

      // pane_not_found -> transitions slot to ClosedPaneTombstone!
      mode = 'notFound';
      preview.refresh(key);
      await _pumpMicrotasks();
      expect(store.closedPaneTombstones.containsKey(key), isTrue);
    });
  });
}
