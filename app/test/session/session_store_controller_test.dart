import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import '../machines/test_harness.dart';
import '../support/mock_ssh_server.dart';

final class _FakePaneStreamOwnership implements PaneStreamOwnership {
  final Set<(String machineId, int connectionGeneration, int streamGeneration)>
  ownedStreams = {};
  final Set<(String machineId, int connectionGeneration, String paneId)>
  activeStatusStreams = {};

  @override
  bool isOwnedStream(
    String machineId,
    int connectionGeneration,
    int streamGeneration,
  ) {
    return ownedStreams.contains((
      machineId,
      connectionGeneration,
      streamGeneration,
    ));
  }

  @override
  bool hasActiveStatusStream(
    String machineId,
    int connectionGeneration,
    String paneId,
  ) {
    return activeStatusStreams.contains((
      machineId,
      connectionGeneration,
      paneId,
    ));
  }
}

final class _MutableMachineSource implements MachineProfileSource {
  _MutableMachineSource([List<MachineProfile> initial = const []])
    : _machines = List<MachineProfile>.of(initial);

  final List<MachineProfile> _machines;
  final List<void Function()> _listeners = [];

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

  void setMachines(List<MachineProfile> next) {
    _machines
      ..clear()
      ..addAll(next);
    for (final l in List<void Function()>.from(_listeners)) {
      l();
    }
  }

  @override
  void addListener(void Function() listener) => _listeners.add(listener);

  @override
  void removeListener(void Function() listener) => _listeners.remove(listener);
}

MachineProfile _machine(
  String id, {
  String name = 'MacBook',
  String host = '100.64.0.10',
  String? sessionName,
}) {
  return MachineProfile(
    id: id,
    name: name,
    host: host,
    port: 22,
    username: 'alexis',
    sessionName: sessionName,
    createdAt: DateTime.utc(2026, 11, 25),
  );
}

SessionSnapshot _snapshot({
  List<WorkspaceInfo>? workspaces,
  List<TabInfo>? tabs,
  List<PaneInfo>? panes,
  List<PaneLayoutSnapshot>? layouts,
  List<AgentInfo>? agents,
  String? focusedWorkspaceId,
  String? focusedTabId,
  String? focusedPaneId,
}) {
  final effectivePanes =
      panes ??
      [
        PaneInfo(
          paneId: 'p-1',
          terminalId: 'term-1',
          workspaceId: 'ws-1',
          tabId: 't-1',
          focused: true,
          agentStatus: AgentStatus.working,
          revision: 1,
          agent: 'claude',
        ),
      ];
  return SessionSnapshot(
    version: '0.9.0',
    protocol: 22,
    workspaces:
        workspaces ??
        [
          WorkspaceInfo(
            workspaceId: 'ws-1',
            number: 1,
            label: 'api',
            focused: true,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 't-1',
            agentStatus: AgentStatus.working,
          ),
        ],
    tabs:
        tabs ??
        [
          const TabInfo(
            tabId: 't-1',
            workspaceId: 'ws-1',
            number: 1,
            label: 'main',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.working,
          ),
        ],
    panes: effectivePanes,
    layouts: layouts ?? const [],
    agents:
        agents ??
        [
          for (final p in effectivePanes)
            if (p.agent != null ||
                p.displayAgent != null ||
                (p.agentStatus != AgentStatus.idle &&
                    p.agentStatus != AgentStatus.unknown))
              AgentInfo(
                terminalId: p.terminalId,
                agentStatus: p.agentStatus,
                workspaceId: p.workspaceId,
                tabId: p.tabId,
                paneId: p.paneId,
                focused: p.focused,
                revision: p.revision,
                agent: p.agent ?? p.displayAgent,
                displayAgent: p.displayAgent,
                stateLabels: p.stateLabels,
                tokens: p.tokens,
              ),
        ],
    focusedWorkspaceId: focusedWorkspaceId ?? 'ws-1',
    focusedTabId: focusedTabId ?? 't-1',
    focusedPaneId: focusedPaneId ?? 'p-1',
  );
}

Future<void> _pumpMicrotasks([int count = 8]) async {
  for (var i = 0; i < count; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('EndpointKey includes the key ID and excludes password policy', () {
    final profile = _machine('11111111-1111-4111-8111-111111111111');
    final key = profile.copyWith(
      authMode: AuthMode.privateKey,
      keyId: MachineProfile.generateUuidV4,
    );
    final endpoint = EndpointKey.fromProfile(key);
    final renamed = EndpointKey.fromProfile(key.copyWith(name: 'Renamed'));
    expect(renamed, endpoint);
    expect(renamed.hashCode, endpoint.hashCode);
    expect(
      endpoint.hashCode,
      Object.hash(
        endpoint.host,
        endpoint.port,
        endpoint.username,
        endpoint.authMode,
        endpoint.keyId,
        endpoint.sessionName,
        endpoint.customSocketPath,
      ),
    );
    expect(
      EndpointKey.fromProfile(
        key.copyWith(keyId: MachineProfile.generateUuidV4),
      ),
      isNot(endpoint),
    );

    final password = profile.copyWith(authMode: AuthMode.password);
    final ask = password.copyWith(rememberPassword: false);
    expect(EndpointKey.fromProfile(ask), EndpointKey.fromProfile(password));
    expect(
      EndpointKey.fromProfile(ask).hashCode,
      EndpointKey.fromProfile(password).hashCode,
    );
  });

  test(
    'auth endpoint edits evict snapshots and retain focused tombstones',
    () async {
      final profile = _machine('11111111-1111-4111-8111-111111111111')
          .copyWith(authMode: AuthMode.password);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: SecureKnownHostRepository(
          store: InMemorySecureKeyValueStore(),
        ),
        gateway: gateway,
      );
      final source = _MutableMachineSource([profile]);
      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
      );
      addTearDown(pool.dispose);
      addTearDown(store.dispose);
      gateway.onCommand = (command, _) {
        if (command is FetchSessionSnapshot) {
          gateway.emit(
            SessionSnapshotResponse(
              callId: command.callId,
              machineId: command.machineId,
              snapshot: _snapshot(),
            ),
          );
        } else if (command is CompleteSessionSync) {
          gateway.emit(
            SessionSyncCompleted(
              callId: command.callId,
              result: CompleteSessionSyncResult(
                machineId: command.machineId,
                connectionGeneration: command.connectionGeneration,
                overflow: false,
                flushedCount: 0,
              ),
            ),
          );
        }
      };

      Future<void> connect(int generation) async {
        gateway.emitState(
          MachineTransportState(
            machineId: profile.id,
            connectionGeneration: generation,
            phase: ConnectionPhase.connected,
          ),
        );
        gateway.emit(
          SessionSyncBoundary(
            machineId: profile.id,
            connectionGeneration: generation,
            readyForSnapshot: true,
            overflow: false,
          ),
        );
        await _pumpMicrotasks();
        expect(store.stateFor(profile.id)?.snapshot, isNotNull);
      }

      await connect(1);
      final initial = store.stateFor(profile.id)!.snapshot;
      final ask = profile.copyWith(rememberPassword: false);
      source.setMachines([ask]);
      expect(store.stateFor(profile.id)?.snapshot, same(initial));
      gateway.emitState(
        MachineTransportState(
          machineId: profile.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.reconnecting,
        ),
      );
      await _pumpMicrotasks();
      expect(store.stateFor(profile.id)?.snapshot, same(initial));
      expect(store.stateFor(profile.id)?.syncPhase, SessionSyncPhase.stale);

      final portChanged = ask.copyWith(port: 2222);
      final usernameChanged = portChanged.copyWith(username: 'different');
      final privateKey = usernameChanged.copyWith(
        authMode: AuthMode.privateKey,
        keyId: MachineProfile.generateUuidV4,
      );
      var generation = 2;
      for (final next in [
        portChanged,
        usernameChanged,
        privateKey,
        privateKey.copyWith(keyId: MachineProfile.generateUuidV4),
      ]) {
        await connect(generation++);
        final livePane = PaneKey(profile.id, 'p-1');
        store.setFocusedDetailPane(livePane);
        source.setMachines([next]);
        expect(store.stateFor(profile.id)?.snapshot, isNull);
        final tombstone = store.focusedDetailPaneKey;
        expect(tombstone, isNotNull);
        expect(tombstone, isNot(livePane));
        expect(store.closedPaneTombstones.containsKey(tombstone), isTrue);
      }
    },
  );

  group('SessionStoreController sync & buffering', () {
    test('early connectionGeneration assignment + _pendingFlushEvents drain including targeted events during manual resync + plugin.list', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
      );
      final m1 = _machine('11111111-1111-4111-8111-111111111111');
      final source = _MutableMachineSource([m1]);
      final ownership = _FakePaneStreamOwnership();
      var activeStreamGen = 1;

      final snapshotCompleter = Completer<SessionSnapshot>();
      var syncCount = 0;
      var resetCount = 0;

      gateway.onCommand = (cmd, gw) {
        if (cmd is OpenPaneSubscription) {
          activeStreamGen = cmd.streamGeneration;
          gw.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: 1,
              streamGeneration: cmd.streamGeneration,
            ),
          );
        } else if (cmd is FetchSessionSnapshot) {
          syncCount++;
          if (syncCount == 1) {
            unawaited(
              snapshotCompleter.future.then(
                (snap) => gw.emit(
                  SessionSnapshotResponse(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    snapshot: snap,
                  ),
                ),
              ),
            );
          } else {
            // Manual RESYNC: emit targeted PaneSubscriptionData while syncPhase == syncing!
            gw.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionData(
                  machineId: m1.id,
                  connectionGeneration: 1,
                  streamGeneration: activeStreamGen,
                  envelope: SubscriptionEventEnvelope(
                    event: SubscriptionEventKind.paneAgentStatusChanged,
                    data: PaneAgentStatusChangedSubscriptionEvent(
                      paneId: 'p-1',
                      workspaceId: 'ws-1',
                      agentStatus: AgentStatus.blocked,
                      title: 'Buffered during resync',
                    ),
                  ),
                ),
              ),
            );
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(),
              ),
            );
          }
        } else if (cmd is CompleteSessionSync) {
          // Emit flushed global event BEFORE SessionSyncCompleted.
          if (syncCount == 1) {
            gw.emit(
              EventReceived(
                machineId: m1.id,
                connectionGeneration: cmd.connectionGeneration,
                envelope: const EventEnvelope(
                  event: EventKind.paneOutputChanged,
                  data: PaneOutputChangedEvent(
                    paneId: 'p-1',
                    workspaceId: 'ws-1',
                    revision: 4,
                  ),
                ),
              ),
            );
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: syncCount == 1 ? 1 : 0,
              ),
            ),
          );
        } else if (cmd is ResetSessionSyncBuffer) {
          resetCount++;
        } else if (cmd is SendRpc && cmd.request.method == 'plugin.list') {
          expect(cmd.suppressCoupledRecoveryOnStalledOpen, isTrue);
          gw.emit(
            RpcResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              success: HerdrSuccessResponse(
                id: cmd.request.id,
                result: {
                  'type': 'plugin_list',
                  'plugins': [
                    {
                      'plugin_id': 'herdr-greenlight',
                      'name': 'Greenlight',
                      'version': '0.1.0',
                      'manifest_path': '/p/manifest.json',
                      'plugin_root': '/p',
                      'enabled': true,
                    },
                  ],
                },
              ),
            ),
          );
        }
      };

      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
        paneStreamOwnership: ownership,
      );

      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
          serverVersion: '0.9.0',
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();

      // Step 1: connectionGeneration recorded immediately before completeSessionSync.
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.syncing);
      expect(store.stateFor(m1.id)?.connectionGeneration, 1);
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.none);

      snapshotCompleter.complete(_snapshot());
      await _pumpMicrotasks();

      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.live);
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.live);
      expect(store.stateFor(m1.id)?.snapshot?.paneById('p-1')?.revision, 4);
      expect(store.stateFor(m1.id)?.installedPlugins.map((p) => p.pluginId), [
        'herdr-greenlight',
      ]);

      // Open a targeted pane subscription stream and register it in ownership
      final subHandle = await pool.openPaneSubscription(m1.id, const [
        PaneAgentStatusChangedSubscription(paneId: 'p-1'),
      ], expectedConnectionGeneration: 1);
      ownership.ownedStreams.add((m1.id, 1, subHandle.streamGeneration));

      // Manual RESYNC buffers accepted targeted PaneSubscriptionData during syncing!
      await store.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(resetCount, 1);
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.live);
      expect(
        store.stateFor(m1.id)?.snapshot?.paneById('p-1')?.agentStatus,
        AgentStatus.blocked,
      );
      expect(store.liveBlockedCount, 1);

      await store.dispose();
      await pool.dispose();
    });

    test('save-before-reload: MachineShellController.saveMachine publishes profile before connectMachine AND unmatched SessionSyncBoundary buffer converges', () async {
      final kv = InMemorySecureKeyValueStore();
      final machineRepo = SecureMachineRepository(store: kv);
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final mNew = _machine('22222222-2222-4222-8222-222222222222');
      await knownHostRepo.trustFirstUse(
        hostPortKey: mNew.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );

      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
        machineRepository: machineRepo,
      );
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: knownHostRepo,
        transportPool: pool,
      );
      final shell = MachineShellController(
        machineRepository: machineRepo,
        knownHostRepository: knownHostRepo,
        transportPool: pool,
        coordinator: coordinator,
        bufferUntilSyncComplete: true,
      );
      var sawMachineBeforeConnect = false;
      gateway.onCommand = (cmd, gw) {
        if (cmd is ConnectMachine) {
          sawMachineBeforeConnect = shell.machineById(cmd.profile.id) != null;
          gw.emitState(
            MachineTransportState(
              machineId: cmd.profile.id,
              connectionGeneration: 1,
              phase: ConnectionPhase.connected,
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
        } else if (cmd is FetchSessionSnapshot) {
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(),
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

      final store = SessionStoreController(
        machineSource: shell,
        transportPool: pool,
      );

      await shell.saveMachine(mNew);
      await _pumpMicrotasks();
      expect(sawMachineBeforeConnect, isTrue);
      expect(store.stateFor(mNew.id)?.syncPhase, SessionSyncPhase.live);

      // Also verify retained unmatched SessionSyncBoundary when boundary arrives BEFORE source notifies:
      final mRetained = _machine('33333333-3333-4333-8333-333333333333');
      final source2 = _MutableMachineSource();
      final gateway2 = FakeTransportGateway();
      final pool2 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway2,
      );
      gateway2.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(),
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
      final store2 = SessionStoreController(
        machineSource: source2,
        transportPool: pool2,
      );
      gateway2.emitState(
        MachineTransportState(
          machineId: mRetained.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway2.emit(
        SessionSyncBoundary(
          machineId: mRetained.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(store2.stateFor(mRetained.id), isNull);

      // Now source publishes mRetained -> retained boundary is immediately consumed!
      source2.setMachines([mRetained]);
      await _pumpMicrotasks();
      expect(store2.stateFor(mRetained.id)?.syncPhase, SessionSyncPhase.live);

      await store2.dispose();
      await pool2.dispose();
      await store.dispose();
      await shell.dispose();
      await pool.dispose();
    });

    test('overflow retries max 4 fetches -> SessionSyncOverflowError; SessionSnapshotParseError non-retryable; first-sync syncing -> disconnected', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
      );
      final m1 = _machine('11111111-1111-4111-8111-111111111111');
      final source = _MutableMachineSource([m1]);
      var snapshotCalls = 0;

      gateway.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          snapshotCalls++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: true,
                flushedCount: 0,
              ),
            ),
          );
        }
      };

      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
        overflowRetryDelay: Duration.zero,
        snapshotRetryDelay: (_) => Duration.zero,
      );

      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks(20);

      expect(snapshotCalls, 4);
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.syncError);
      expect(store.stateFor(m1.id)?.syncError, isA<SessionSyncOverflowError>());
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.none);

      // Parse error is non-retryable (1 fetch) -> syncError
      snapshotCalls = 0;
      gateway.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          snapshotCalls++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              parseError: const SessionSnapshotParseError('bad json'),
            ),
          );
        }
      };
      await store.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(snapshotCalls, 1);
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.syncError);
      expect(
        store.stateFor(m1.id)?.syncError,
        isA<SessionSnapshotParseError>(),
      );

      // Disconnect during first-sync (snapshot == null, syncPhase == syncing) -> disconnected + freshness == none
      final heldFetch = Completer<void>();
      gateway.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          unawaited(
            heldFetch.future.then((_) {
              gw.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  transportError: const HerdrTransportError(
                    kind: HerdrTransportErrorKind.disconnectedInFlight,
                    message: 'disconnected',
                    isRetryable: true,
                  ),
                ),
              );
            }),
          );
        }
      };
      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 2,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 2,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.syncing);

      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 3,
          phase: ConnectionPhase.reconnecting,
        ),
      );
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.disconnected);
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.none);
      heldFetch.complete();
      await _pumpMicrotasks();

      await store.dispose();
      await pool.dispose();
    });
  });

  group('SessionStoreController §2.3 live reconciliation & §2.4-2.5 semantics', () {
    test('pane-A already blocked + unstreamed pane-B blocked + streamed pane-C transition does NOT cancel reconciliation; all-streamed cancels', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
      );
      final m1 = _machine('11111111-1111-4111-8111-111111111111');
      final source = _MutableMachineSource([m1]);
      final ownership = _FakePaneStreamOwnership();
      ownership.ownedStreams.add((m1.id, 1, 1));
      ownership.ownedStreams.add((m1.id, 1, 2));
      // Pane A & C have active status streams, Pane B does NOT!
      ownership.activeStatusStreams.add((m1.id, 1, 'p-a'));
      ownership.activeStatusStreams.add((m1.id, 1, 'p-c'));

      final initialSnap = _snapshot(
        workspaces: [
          WorkspaceInfo(
            workspaceId: 'ws-1',
            number: 1,
            label: 'api',
            focused: true,
            paneCount: 3,
            tabCount: 1,
            activeTabId: 't-1',
            agentStatus: AgentStatus.blocked,
          ),
        ],
        panes: [
          PaneInfo(
            paneId: 'p-a',
            terminalId: 'ta',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: true,
            agentStatus: AgentStatus.blocked,
            revision: 1,
            agent: 'claude',
          ),
          PaneInfo(
            paneId: 'p-b',
            terminalId: 'tb',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: false,
            agentStatus: AgentStatus.working,
            revision: 1,
            agent: 'codex',
          ),
          PaneInfo(
            paneId: 'p-c',
            terminalId: 'tc',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: false,
            agentStatus: AgentStatus.working,
            revision: 1,
            agent: 'gemini',
          ),
        ],
      );

      final reconciledSnap = _snapshot(
        workspaces: initialSnap.workspaces,
        panes: [
          initialSnap.panes[0],
          initialSnap.panes[1].copyWith(agentStatus: AgentStatus.blocked),
          initialSnap.panes[2].copyWith(agentStatus: AgentStatus.done),
        ],
      );

      var fetchCalls = 0;
      gateway.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetchCalls++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: fetchCalls == 1 ? initialSnap : reconciledSnap,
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

      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
        paneStreamOwnership: ownership,
        statusReconcileDelay: const Duration(milliseconds: 25),
      );

      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(fetchCalls, 1);

      // Unstreamed pane B becomes blocked while ws-1 stays blocked -> workspace_updated(blocked)
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.workspaceUpdated,
            data: WorkspaceUpdatedEvent(
              workspace: initialSnap.workspaces.single,
            ),
          ),
        ),
      );
      // Streamed pane C transitions working -> done BEFORE timer fires.
      gateway.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionData(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: 2,
            envelope: SubscriptionEventEnvelope(
              event: SubscriptionEventKind.paneAgentStatusChanged,
              data: PaneAgentStatusChangedSubscriptionEvent(
                paneId: 'p-c',
                workspaceId: 'ws-1',
                agentStatus: AgentStatus.done,
              ),
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      // Reconciliation MUST NOT have been cancelled by pane C!
      expect(fetchCalls, 2);
      expect(
        store.stateFor(m1.id)?.snapshot?.paneById('p-b')?.agentStatus,
        AgentStatus.blocked,
      );
      expect(store.liveBlockedCount, 2);

      // Now cover pane B with an active status stream -> workspace_updated(blocked) skips reconciliation!
      ownership.activeStatusStreams.add((m1.id, 1, 'p-b'));
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.workspaceUpdated,
            data: WorkspaceUpdatedEvent(
              workspace: initialSnap.workspaces.single,
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(fetchCalls, 2);

      await store.dispose();
      await pool.dispose();
    });

    test('single-owner live reconcile merges global + post-dispatch targeted events and runs _needsFollowUpReconcile', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
      );
      final m1 = _machine('11111111-1111-4111-8111-111111111111');
      final source = _MutableMachineSource([m1]);
      final ownership = _FakePaneStreamOwnership();

      final reconcileGate = Completer<void>();
      var fetchCount = 0;

      gateway.onCommand = (cmd, gw) {
        if (cmd is OpenPaneSubscription) {
          gw.emit(
            PaneSubscriptionOpenResult(
              callId: cmd.callId,
              machineId: cmd.machineId,
              connectionGeneration: 1,
              streamGeneration: cmd.streamGeneration,
            ),
          );
        } else if (cmd is FetchSessionSnapshot) {
          fetchCount++;
          if (fetchCount == 1) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(),
              ),
            );
          } else if (fetchCount == 2) {
            unawaited(
              reconcileGate.future.then((_) {
                gw.emit(
                  SessionSnapshotResponse(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    snapshot: _snapshot(),
                  ),
                );
              }),
            );
          } else {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(
                  panes: [
                    PaneInfo(
                      paneId: 'p-1',
                      terminalId: 'term-1',
                      workspaceId: 'ws-1',
                      tabId: 't-1',
                      focused: true,
                      agentStatus: AgentStatus.done,
                      revision: 10,
                    ),
                  ],
                ),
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
        }
      };

      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
        paneStreamOwnership: ownership,
        orphanReconcileDelay: const Duration(milliseconds: 10),
        followUpReconcileDelay: const Duration(milliseconds: 10),
      );

      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();

      final subHandle = await pool.openPaneSubscription(m1.id, const [
        PaneScrollChangedSubscription(paneId: 'p-1'),
      ], expectedConnectionGeneration: 1);
      ownership.ownedStreams.add((m1.id, 1, subHandle.streamGeneration));

      // Trigger orphan reconcile via tab_created for missing workspace.
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.tabCreated,
            data: TabCreatedEvent(
              tab: TabInfo(
                tabId: 't-orphan',
                workspaceId: 'ws-missing',
                number: 1,
                label: 'orphan',
                focused: false,
                paneCount: 0,
                agentStatus: AgentStatus.idle,
              ),
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(fetchCount, 2);

      // While reconcile #2 is in flight: emit global output event, targeted scroll event, and another orphan (sets _needsFollowUpReconcile).
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.paneOutputChanged,
            data: PaneOutputChangedEvent(
              paneId: 'p-1',
              workspaceId: 'ws-1',
              revision: 9,
            ),
          ),
        ),
      );
      gateway.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionData(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: subHandle.streamGeneration,
            envelope: const SubscriptionEventEnvelope(
              event: SubscriptionEventKind.paneScrollChanged,
              data: PaneScrollChangedEvent(
                paneId: 'p-1',
                workspaceId: 'ws-1',
                scroll: PaneScrollInfo(
                  offsetFromBottom: 5,
                  maxOffsetFromBottom: 50,
                  viewportRows: 24,
                ),
              ),
            ),
          ),
        ),
      );
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.paneAgentDetected,
            data: PaneAgentDetectedEvent(
              paneId: 'p-missing',
              workspaceId: 'ws-1',
              agent: 'codex',
            ),
          ),
        ),
      );
      await _pumpMicrotasks();

      // Complete reconcile #2 -> merges global rev=9 & targeted scroll, then triggers follow-up #3!
      reconcileGate.complete();
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)?.snapshot?.paneById('p-1')?.revision, 9);
      expect(
        store
            .stateFor(m1.id)
            ?.snapshot
            ?.paneById('p-1')
            ?.scroll
            ?.offsetFromBottom,
        5,
      );

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(fetchCount, 3);
      expect(store.stateFor(m1.id)?.snapshot?.paneById('p-1')?.revision, 10);

      // Unowned stream notification is ignored
      gateway.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionData(
            machineId: m1.id,
            connectionGeneration: 1,
            streamGeneration: 999,
            envelope: SubscriptionEventEnvelope(
              event: SubscriptionEventKind.paneAgentStatusChanged,
              data: PaneAgentStatusChangedSubscriptionEvent(
                paneId: 'p-1',
                workspaceId: 'ws-1',
                agentStatus: AgentStatus.blocked,
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(
        store.stateFor(m1.id)?.snapshot?.paneById('p-1')?.agentStatus,
        AgentStatus.done,
      );

      await store.dispose();
      await pool.dispose();
    });

    test('navigation survival: (machineId, paneId) retargeting, ClosedPaneTombstone on tab_closed/workspace_closed/endpointKey edit, stale liveBlockedCount exclusion', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
      );
      final m1 = _machine('11111111-1111-4111-8111-111111111111', name: 'Mac');
      final m2 = _machine(
        '22222222-2222-4222-8222-222222222222',
        name: 'Linux',
        host: '100.64.0.20',
      );
      final source = _MutableMachineSource([m1, m2]);

      final snap = _snapshot(
        workspaces: [
          WorkspaceInfo(
            workspaceId: 'ws-1',
            number: 1,
            label: 'api',
            focused: true,
            paneCount: 2,
            tabCount: 2,
            activeTabId: 't-1',
            agentStatus: AgentStatus.blocked,
          ),
          WorkspaceInfo(
            workspaceId: 'ws-2',
            number: 2,
            label: 'mob',
            focused: false,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 't-3',
            agentStatus: AgentStatus.idle,
          ),
        ],
        tabs: [
          const TabInfo(
            tabId: 't-1',
            workspaceId: 'ws-1',
            number: 1,
            label: 'one',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.blocked,
          ),
          const TabInfo(
            tabId: 't-2',
            workspaceId: 'ws-1',
            number: 2,
            label: 'two',
            focused: false,
            paneCount: 1,
            agentStatus: AgentStatus.working,
          ),
          const TabInfo(
            tabId: 't-3',
            workspaceId: 'ws-2',
            number: 1,
            label: 'three',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.idle,
          ),
        ],
        panes: [
          PaneInfo(
            paneId: 'p-1',
            terminalId: 't1',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: true,
            agentStatus: AgentStatus.blocked,
            revision: 1,
            agent: 'claude',
          ),
          PaneInfo(
            paneId: 'p-2',
            terminalId: 't2',
            workspaceId: 'ws-1',
            tabId: 't-2',
            focused: false,
            agentStatus: AgentStatus.working,
            revision: 1,
            agent: 'codex',
          ),
          PaneInfo(
            paneId: 'p-3',
            terminalId: 't3',
            workspaceId: 'ws-2',
            tabId: 't-3',
            focused: false,
            agentStatus: AgentStatus.idle,
            revision: 1,
            agent: 'zsh',
          ),
        ],
      );

      gateway.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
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

      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
      );
      expect(store.activeHostScope, isNull); // > 1 host defaults to ALL HOSTS

      for (final m in [m1, m2]) {
        gateway.emitState(
          MachineTransportState(
            machineId: m.id,
            connectionGeneration: 1,
            phase: ConnectionPhase.connected,
          ),
        );
        gateway.emit(
          SessionSyncBoundary(
            machineId: m.id,
            connectionGeneration: 1,
            readyForSnapshot: true,
            overflow: false,
          ),
        );
      }
      await _pumpMicrotasks();
      expect(store.liveBlockedCount, 2);

      // Disconnect m2 -> stale host excluded from liveBlockedCount, listed in staleHosts!
      gateway.emitState(
        MachineTransportState(
          machineId: m2.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.reconnecting,
        ),
      );
      await _pumpMicrotasks();
      expect(store.stateFor(m2.id)?.freshness, SessionFreshness.stale);
      expect(store.liveBlockedCount, 1);
      expect(store.liveBlockedAgents.single.machine.id, m1.id);
      expect(store.staleHosts.single.machine.id, m2.id);

      // Scope to ws-1 and expand p-1, then move p-1 -> p-1-moved in ws-2!
      store.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));
      store.expandPane(PaneKey(m1.id, 'p-1'));
      store.openFullscreenPane(PaneKey(m1.id, 'p-1'));
      store.expandPane(PaneKey(m1.id, 'p-2'));

      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p-1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 't-1',
              pane: PaneInfo(
                paneId: 'p-1-moved',
                terminalId: 't1',
                workspaceId: 'ws-2',
                tabId: 't-3',
                focused: true,
                agentStatus: AgentStatus.blocked,
                revision: 2,
                agent: 'claude',
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store.fullscreenPaneKey, PaneKey(m1.id, 'p-1-moved'));
      expect(store.expandedPaneKeys, contains(PaneKey(m1.id, 'p-1-moved')));
      expect(store.scopedWorkspaceKey, WorkspaceKey(m1.id, 'ws-2'));

      // Close tab t-2 -> p-2 transitions to ClosedPaneTombstone
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.tabClosed,
            data: TabClosedEvent(tabId: 't-2', workspaceId: 'ws-1'),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(
        store.closedPaneTombstones[PaneKey(m1.id, 'p-2')]?.displayName,
        'two',
      );
      expect(
        store.closedPaneTombstones[PaneKey(m1.id, 'p-2')]?.workspaceLabel,
        '#1 api',
      );

      // Close workspace ws-2 -> p-1-moved transitions to ClosedPaneTombstone & scopedWorkspaceKey clears
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.workspaceClosed,
            data: WorkspaceClosedEvent(workspaceId: 'ws-2'),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store.scopedWorkspaceKey, isNull);
      expect(
        store.closedPaneTombstones[PaneKey(m1.id, 'p-1-moved')]?.displayName,
        'three',
      );

      // Edit m1 endpointKey -> evicts session state
      final m1Edited = m1.copyWith(host: '100.64.0.99');
      source.setMachines([m1Edited, m2]);
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)?.snapshot, isNull);
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.none);

      // Delete m1 -> purges m1 state & tombstones and auto-scopes single remaining host m2
      source.setMachines([m2]);
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id), isNull);
      expect(
        store.closedPaneTombstones.keys.where((k) => k.machineId == m1.id),
        isEmpty,
      );
      expect(store.activeHostScope, m2.id);

      await store.dispose();
      await pool.dispose();
    });

    test('disconnect RPC error before stateChange transitions cold sync to disconnected and cached sync to stale; flush buffer rejects orphan events', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
      );
      final m1 = _machine('11111111-1111-4111-8111-111111111111');
      final source = _MutableMachineSource([m1]);
      var fetchIdx = 0;

      gateway.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetchIdx++;
          if (fetchIdx == 1) {
            // Cold sync fails immediately with disconnectedInFlight BEFORE stateChange
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                transportError: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.disconnectedInFlight,
                  message: 'dropped before stateChange',
                  isRetryable: true,
                ),
              ),
            );
          } else if (fetchIdx == 2) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(),
              ),
            );
          } else {
            // Cached resync fails immediately with notConnected BEFORE stateChange
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                transportError: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.notConnected,
                  message: 'not connected before stateChange',
                  isRetryable: false,
                ),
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
        }
      };

      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
      );

      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.disconnected);
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.none);

      // Now connect and sync cleanly, then resync and return notConnected before stateChange
      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 2,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 2,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.live);

      await store.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.stale);
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.stale);
      expect(store.stateFor(m1.id)?.snapshot, isNotNull);

      await store.dispose();
      await pool.dispose();
    });

    test('RESYNC pane_moved retargets open pane IDs on both sides of snapshot without false tombstones; silent reconcile parse error keeps host live', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
      );
      final m1 = _machine('11111111-1111-4111-8111-111111111111');
      final source = _MutableMachineSource([m1]);
      var fetchIdx = 0;

      final ws1 = WorkspaceInfo(
        workspaceId: 'ws-1',
        number: 1,
        label: 'api',
        focused: true,
        paneCount: 1,
        tabCount: 1,
        activeTabId: 't-1',
        agentStatus: AgentStatus.working,
      );
      final ws2 = WorkspaceInfo(
        workspaceId: 'ws-2',
        number: 2,
        label: 'mob',
        focused: false,
        paneCount: 1,
        tabCount: 1,
        activeTabId: 't-2',
        agentStatus: AgentStatus.working,
      );
      const tab1 = TabInfo(
        tabId: 't-1',
        workspaceId: 'ws-1',
        number: 1,
        label: 'one',
        focused: true,
        paneCount: 1,
        agentStatus: AgentStatus.working,
      );
      const tab2 = TabInfo(
        tabId: 't-2',
        workspaceId: 'ws-2',
        number: 1,
        label: 'two',
        focused: false,
        paneCount: 1,
        agentStatus: AgentStatus.working,
      );
      final movedPane = PaneInfo(
        paneId: 'p-new',
        terminalId: 'term-1',
        workspaceId: 'ws-2',
        tabId: 't-2',
        focused: true,
        agentStatus: AgentStatus.working,
        revision: 2,
        agent: 'claude',
      );

      gateway.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetchIdx++;
          if (fetchIdx == 1) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(workspaces: [ws1, ws2], tabs: [tab1, tab2]),
              ),
            );
          } else if (fetchIdx == 2) {
            // RESYNC #1: snapshot taken BEFORE move; buffered pane_moved re-keys p-1 -> p-new
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(workspaces: [ws1, ws2], tabs: [tab1, tab2]),
              ),
            );
          } else if (fetchIdx == 3) {
            // RESYNC #2: snapshot taken AFTER move; replay skips graph move, retargets p-new -> p-new-2
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(
                  workspaces: [ws1, ws2],
                  tabs: [tab1, tab2],
                  panes: [movedPane.copyWith(paneId: 'p-new-2', revision: 3)],
                ),
              ),
            );
          } else {
            // Silent live reconcile returns SessionSnapshotParseError
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                parseError: const SessionSnapshotParseError('corrupt silent'),
              ),
            );
          }
        } else if (cmd is CompleteSessionSync) {
          if (fetchIdx == 2) {
            gw.emit(
              EventReceived(
                machineId: m1.id,
                connectionGeneration: cmd.connectionGeneration,
                envelope: EventEnvelope(
                  event: EventKind.paneMoved,
                  data: PaneMovedEvent(
                    previousPaneId: 'p-1',
                    previousWorkspaceId: 'ws-1',
                    previousTabId: 't-1',
                    pane: movedPane,
                  ),
                ),
              ),
            );
          } else if (fetchIdx == 3) {
            gw.emit(
              EventReceived(
                machineId: m1.id,
                connectionGeneration: cmd.connectionGeneration,
                envelope: EventEnvelope(
                  event: EventKind.paneMoved,
                  data: PaneMovedEvent(
                    previousPaneId: 'p-new',
                    previousWorkspaceId: 'ws-2',
                    previousTabId: 't-2',
                    pane: movedPane.copyWith(paneId: 'p-new-2', revision: 3),
                  ),
                ),
              ),
            );
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetchIdx >= 2 ? 1 : 0,
              ),
            ),
          );
        }
      };

      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
        orphanReconcileDelay: const Duration(milliseconds: 10),
      );

      gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();

      store.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));
      store.openFullscreenPane(PaneKey(m1.id, 'p-1'));

      await store.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(store.fullscreenPaneKey, PaneKey(m1.id, 'p-new'));
      expect(store.scopedWorkspaceKey, WorkspaceKey(m1.id, 'ws-2'));
      expect(store.closedPaneTombstones, isEmpty);

      await store.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(store.fullscreenPaneKey, PaneKey(m1.id, 'p-new-2'));
      expect(store.closedPaneTombstones, isEmpty);

      // Trigger silent live reconcile parse error -> host MUST remain live & accept subsequent events!
      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.paneAgentDetected,
            data: PaneAgentDetectedEvent(
              paneId: 'missing-pane',
              workspaceId: 'ws-2',
              agent: 'codex',
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(store.stateFor(m1.id)?.syncPhase, SessionSyncPhase.live);
      expect(store.stateFor(m1.id)?.freshness, SessionFreshness.live);

      gateway.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.paneAgentStatusChanged,
            data: PaneAgentStatusChangedEventData(
              paneId: 'p-new-2',
              workspaceId: 'ws-2',
              agentStatus: AgentStatus.blocked,
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store.liveBlockedCount, 1);

      await store.dispose();
      await pool.dispose();
    });

    test('metadata-only status frame & idle with uncovered sibling do NOT cancel reconcile; throwing MachineShellController listener does not abort transport dispatch', () async {
      final kv = InMemorySecureKeyValueStore();
      final machineRepo = SecureMachineRepository(store: kv);
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine('11111111-1111-4111-8111-111111111111');
      await knownHostRepo.trustFirstUse(
        hostPortKey: m1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: testEd25519Key1Fingerprint,
      );
      final gateway = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway,
        machineRepository: machineRepo,
      );
      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: knownHostRepo,
        transportPool: pool,
      );
      final shell = MachineShellController(
        machineRepository: machineRepo,
        knownHostRepository: knownHostRepo,
        transportPool: pool,
        coordinator: coordinator,
      );

      var connectDispatched = false;
      gateway.onCommand = (cmd, gw) {
        if (cmd is ConnectMachine) {
          connectDispatched = true;
        } else if (cmd is UpdateMachineProfile && cmd.reconnectIfActive) {
          connectDispatched = true;
        }
      };
      shell.addListener(() {
        throw StateError('throwing UI listener');
      });
      await shell.saveMachine(m1);
      expect(connectDispatched, isTrue);
      await shell.dispose();
      await pool.dispose();

      // Also test metadata-only frame & idle with uncovered sibling
      final gateway2 = FakeTransportGateway();
      final pool2 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway2,
      );
      final source2 = _MutableMachineSource([m1]);
      final ownership = _FakePaneStreamOwnership();
      var reconcileCount = 0;

      final twoPaneSnap = _snapshot(
        workspaces: [
          WorkspaceInfo(
            workspaceId: 'ws-1',
            number: 1,
            label: 'api',
            focused: true,
            paneCount: 2,
            tabCount: 1,
            activeTabId: 't-1',
            agentStatus: AgentStatus.working,
          ),
        ],
        panes: [
          PaneInfo(
            paneId: 'p-1',
            terminalId: 't1',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: true,
            agentStatus: AgentStatus.working,
            revision: 1,
          ),
          PaneInfo(
            paneId: 'p-2',
            terminalId: 't2',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: false,
            agentStatus: AgentStatus.idle,
            revision: 1,
          ),
        ],
      );

      gateway2.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          reconcileCount++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: twoPaneSnap,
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

      final store2 = SessionStoreController(
        machineSource: source2,
        transportPool: pool2,
        paneStreamOwnership: ownership,
        statusReconcileDelay: const Duration(milliseconds: 25),
      );
      gateway2.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway2.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(reconcileCount, 1);

      // workspace_updated(idle) arrives, followed by p-1 -> idle while p-2 is unstreamed!
      gateway2.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.workspaceUpdated,
            data: WorkspaceUpdatedEvent(
              workspace: twoPaneSnap.workspaces.single.copyWith(
                agentStatus: AgentStatus.idle,
              ),
            ),
          ),
        ),
      );
      gateway2.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.paneAgentStatusChanged,
            data: PaneAgentStatusChangedEventData(
              paneId: 'p-1',
              workspaceId: 'ws-1',
              agentStatus: AgentStatus.idle,
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reconcileCount, 2);

      await store2.dispose();
      await pool2.dispose();
    });

    test('replay navigation rejects stale moves, handles chained p1->p2->p3 moves, preserves retry budget across overflow, isolates throwing listeners, avoids follow-up on malformed reconcile snapshot, and publishes host renames/reorders', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine(
        '11111111-1111-4111-8111-111111111111',
        name: 'Alpha',
        host: '100.64.0.1',
      );
      final m2 = _machine(
        '22222222-2222-4222-8222-222222222222',
        name: 'Beta',
        host: '100.64.0.2',
      );

      // 1) Replay rejected move vs chained p1 -> p2 -> p3 (p2 absent from final graph)
      final gateway1 = FakeTransportGateway();
      final pool1 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway1,
      );
      final source1 = _MutableMachineSource([m1]);
      final store1 = SessionStoreController(
        machineSource: source1,
        transportPool: pool1,
        snapshotTimeout: const Duration(seconds: 1),
        overflowRetryDelay: Duration.zero,
        snapshotRetryDelay: (_) => Duration.zero,
      );

      final twoWsSnap = _snapshot(
        workspaces: [
          WorkspaceInfo(
            workspaceId: 'ws-1',
            number: 1,
            label: 'one',
            focused: true,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 't-1',
            agentStatus: AgentStatus.working,
          ),
          WorkspaceInfo(
            workspaceId: 'ws-2',
            number: 2,
            label: 'two',
            focused: false,
            paneCount: 0,
            tabCount: 1,
            activeTabId: 't-2',
            agentStatus: AgentStatus.idle,
          ),
          WorkspaceInfo(
            workspaceId: 'ws-3',
            number: 3,
            label: 'three',
            focused: false,
            paneCount: 0,
            tabCount: 1,
            activeTabId: 't-3',
            agentStatus: AgentStatus.idle,
          ),
        ],
        tabs: const [
          TabInfo(
            tabId: 't-1',
            workspaceId: 'ws-1',
            number: 1,
            label: 't1',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.working,
          ),
          TabInfo(
            tabId: 't-2',
            workspaceId: 'ws-2',
            number: 1,
            label: 't2',
            focused: false,
            paneCount: 0,
            agentStatus: AgentStatus.idle,
          ),
          TabInfo(
            tabId: 't-3',
            workspaceId: 'ws-3',
            number: 1,
            label: 't3',
            focused: false,
            paneCount: 0,
            agentStatus: AgentStatus.idle,
          ),
        ],
        panes: [
          PaneInfo(
            paneId: 'p-1',
            terminalId: 'term-1',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: true,
            agentStatus: AgentStatus.working,
            revision: 10,
          ),
        ],
      );

      var phase1Step = 0;
      Completer<void>? holdStep2Fetch;
      gateway1.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          phase1Step++;
          if (phase1Step == 1) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: twoWsSnap,
              ),
            );
          } else if (phase1Step == 2) {
            holdStep2Fetch = Completer<void>();
            unawaited(
              holdStep2Fetch!.future.then(
                (_) => gw.emit(
                  SessionSnapshotResponse(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    snapshot: twoWsSnap,
                  ),
                ),
              ),
            );
          } else {
            // Step 3: snapshot already has p-3 at ws-3 (from chained pre-snapshot move p-1->p-2->p-3)
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(
                  workspaces: twoWsSnap.workspaces,
                  tabs: twoWsSnap.tabs,
                  panes: [
                    PaneInfo(
                      paneId: 'p-3',
                      terminalId: 'term-1',
                      workspaceId: 'ws-3',
                      tabId: 't-3',
                      focused: true,
                      agentStatus: AgentStatus.working,
                      revision: 20,
                    ),
                  ],
                ),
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
        }
      };

      gateway1.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway1.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();

      store1.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));
      store1.setFullscreenPane(PaneKey(m1.id, 'p-1'));

      // Gen 2 resync: older buffered move p-1 -> ws-2 rev 5 arrives during sync while
      // FetchSessionSnapshot returns p-1 in ws-1 rev 10 (reducer rejects stale move!).
      gateway1.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 2,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway1.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 2,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(phase1Step, 2);
      gateway1.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 2,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p-1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 't-1',
              pane: PaneInfo(
                paneId: 'p-1',
                terminalId: 'term-1',
                workspaceId: 'ws-2',
                tabId: 't-2',
                focused: true,
                agentStatus: AgentStatus.working,
                revision: 5,
              ),
            ),
          ),
        ),
      );
      holdStep2Fetch!.complete();
      await _pumpMicrotasks();
      // Rejected move must NOT switch _scopedWorkspaceKey to ws-2.
      expect(store1.scopedWorkspaceKey, WorkspaceKey(m1.id, 'ws-1'));
      expect(store1.fullscreenPaneKey, PaneKey(m1.id, 'p-1'));
      expect(store1.closedPaneTombstones, isEmpty);

      // Now resync gen 3 where p-1 -> p-2 -> p-3 happened before snapshot, and both moves replay!
      gateway1.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 3,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway1.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 3,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      gateway1.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 3,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p-1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 't-1',
              pane: PaneInfo(
                paneId: 'p-2',
                terminalId: 'term-1',
                workspaceId: 'ws-2',
                tabId: 't-2',
                focused: true,
                agentStatus: AgentStatus.working,
                revision: 15,
              ),
            ),
          ),
        ),
      );
      gateway1.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 3,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p-2',
              previousWorkspaceId: 'ws-2',
              previousTabId: 't-2',
              pane: PaneInfo(
                paneId: 'p-3',
                terminalId: 'term-1',
                workspaceId: 'ws-3',
                tabId: 't-3',
                focused: true,
                agentStatus: AgentStatus.working,
                revision: 20,
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store1.fullscreenPaneKey, PaneKey(m1.id, 'p-3'));
      expect(store1.scopedWorkspaceKey, WorkspaceKey(m1.id, 'ws-3'));
      expect(store1.closedPaneTombstones, isEmpty);

      // 2) Host rename & reorder notifies listeners and updates buildHostGroups while preserving live snapshot
      var notifyCount = 0;
      void listener() => notifyCount++;
      store1.addListener(listener);
      source1.setMachines([m2, m1.copyWith(name: 'AlphaRenamed')]);
      expect(notifyCount, 1);
      final groupsAfterRename = store1.buildHostGroups(respectScopes: false);
      expect(groupsAfterRename.map((g) => g.machine.id).toList(), [
        m2.id,
        m1.id,
      ]);
      expect(groupsAfterRename.last.machine.name, 'AlphaRenamed');
      expect(
        groupsAfterRename.last.sessionState.freshness,
        SessionFreshness.live,
      );
      expect(
        groupsAfterRename.last.sessionState.snapshot?.paneById('p-3'),
        isNotNull,
      );

      // 3) Malformed snapshot on live reconcile does not schedule follow-up even if invalidation arrives
      var malformedFetchCount = 0;
      final holdMalformed = Completer<void>();
      phase1Step = 100;
      gateway1.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          malformedFetchCount++;
          unawaited(
            holdMalformed.future.then(
              (_) => gw.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  parseError: const SessionSnapshotParseError('bad json'),
                ),
              ),
            ),
          );
        }
      };
      // Trigger orphan reconcile
      gateway1.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 3,
          envelope: const EventEnvelope(
            event: EventKind.tabCreated,
            data: TabCreatedEvent(
              tab: TabInfo(
                tabId: 't-orphan-2',
                workspaceId: 'ws-missing',
                number: 1,
                label: 'x',
                focused: false,
                paneCount: 0,
                agentStatus: AgentStatus.idle,
              ),
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(malformedFetchCount, 1);
      // In-flight invalidation arrives while fetch is pending
      gateway1.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 3,
          envelope: const EventEnvelope(
            event: EventKind.tabCreated,
            data: TabCreatedEvent(
              tab: TabInfo(
                tabId: 't-orphan-3',
                workspaceId: 'ws-missing',
                number: 2,
                label: 'y',
                focused: false,
                paneCount: 0,
                agentStatus: AgentStatus.idle,
              ),
            ),
          ),
        ),
      );
      holdMalformed.complete();
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(malformedFetchCount, 1);
      expect(store1.stateFor(m1.id)?.syncPhase, SessionSyncPhase.live);
      expect(store1.stateFor(m1.id)?.freshness, SessionFreshness.live);

      await store1.dispose();
      await pool1.dispose();

      // 4) Overflow does NOT reset 3-retry transport budget + throwing listener isolation
      final gateway2 = FakeTransportGateway();
      final pool2 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway2,
      );
      final source2 = _MutableMachineSource([m1]);
      final store2 = SessionStoreController(
        machineSource: source2,
        transportPool: pool2,
        overflowRetryDelay: Duration.zero,
        snapshotRetryDelay: (_) => Duration.zero,
      );

      var throwingListenerCalls = 0;
      var healthyListenerCalls = 0;
      store2.addListener(() {
        throwingListenerCalls++;
        throw StateError('ui listener exploded');
      });
      store2.addListener(() {
        healthyListenerCalls++;
      });

      // Mixed failure sequence:
      // Fetch 1 -> retryable (retry 1)
      // Fetch 2 -> retryable (retry 2)
      // Fetch 3 -> ok snapshot, completeSessionSync -> overflow 1 (budget must stay at 2!)
      // Fetch 4 -> retryable (retry 3)
      // Fetch 5 -> retryable -> must FAIL immediately (exceeds 3 total retries)
      var fetchAttempt = 0;
      gateway2.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetchAttempt++;
          if (fetchAttempt == 1 ||
              fetchAttempt == 2 ||
              fetchAttempt == 4 ||
              fetchAttempt == 5) {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                transportError: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.timeout,
                  message: 'transient timeout',
                  isRetryable: true,
                ),
              ),
            );
          } else {
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: twoWsSnap,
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
                overflow: true,
                flushedCount: 0,
              ),
            ),
          );
        }
      };

      gateway2.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway2.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();

      expect(throwingListenerCalls, greaterThanOrEqualTo(2));
      expect(healthyListenerCalls, throwingListenerCalls);
      expect(fetchAttempt, 5);
      expect(store2.stateFor(m1.id)?.syncPhase, SessionSyncPhase.syncError);
      expect(store2.stateFor(m1.id)?.syncError, isA<HerdrTransportError>());

      await store2.dispose();
      await pool2.dispose();
    });

    test('replay preserves p-1->p-2 + same-ID p-2->p-2 chain, captures tombstone metadata for close-after-move in replay, and live reconcile preserves newer user workspace scope', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
      final initial = _snapshot();
      final workspaces = [
        initial.workspaces.single,
        for (final n in [2, 3])
          WorkspaceInfo(
            workspaceId: 'ws-$n',
            number: n,
            label: 'workspace $n',
            focused: false,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 't-$n',
            agentStatus: AgentStatus.working,
          ),
      ];
      final tabs = [
        initial.tabs.single,
        for (final n in [2, 3])
          TabInfo(
            tabId: 't-$n',
            workspaceId: 'ws-$n',
            number: 1,
            label: 'tab $n',
            focused: false,
            paneCount: 1,
            agentStatus: AgentStatus.working,
          ),
      ];
      final p2 = initial.panes.single.copyWith(
        paneId: 'p-2',
        workspaceId: 'ws-2',
        tabId: 't-2',
        revision: 15,
      );
      final finalP2 = p2.copyWith(
        workspaceId: 'ws-3',
        tabId: 't-3',
        revision: 20,
      );

      // 1) Replay chain p-1 -> p-2 (ws-2) then same-ID p-2 -> p-2 (ws-3) when snapshot has finalP2
      // 2) Replay close after move (p-1 -> p-2 then PaneClosedEvent(p-2)) preserves tombstone metadata
      for (final closes in [false, true]) {
        final gateway = FakeTransportGateway();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
        );
        var fetches = 0;
        gateway.onCommand = (cmd, gw) {
          if (cmd is FetchSessionSnapshot) {
            fetches++;
            final old = fetches == 1 || closes;
            gw.emit(
              SessionSnapshotResponse(
                callId: cmd.callId,
                machineId: cmd.machineId,
                snapshot: _snapshot(
                  workspaces: workspaces,
                  tabs: tabs,
                  panes: old ? initial.panes : [finalP2],
                  focusedWorkspaceId: old ? 'ws-1' : 'ws-3',
                  focusedTabId: old ? 't-1' : 't-3',
                  focusedPaneId: old ? 'p-1' : 'p-2',
                ),
              ),
            );
          } else if (cmd is CompleteSessionSync) {
            if (fetches == 2) {
              for (final event in <EventData>[
                PaneMovedEvent(
                  previousPaneId: 'p-1',
                  previousWorkspaceId: 'ws-1',
                  previousTabId: 't-1',
                  pane: p2,
                ),
                if (closes)
                  const PaneClosedEvent(paneId: 'p-2', workspaceId: 'ws-2')
                else
                  PaneMovedEvent(
                    previousPaneId: 'p-2',
                    previousWorkspaceId: 'ws-2',
                    previousTabId: 't-2',
                    pane: finalP2,
                  ),
              ]) {
                gw.emit(
                  EventReceived(
                    machineId: m1.id,
                    connectionGeneration: cmd.connectionGeneration,
                    envelope: EventEnvelope(event: event.kind, data: event),
                  ),
                );
              }
            }
            gw.emit(
              SessionSyncCompleted(
                callId: cmd.callId,
                result: CompleteSessionSyncResult(
                  machineId: cmd.machineId,
                  connectionGeneration: cmd.connectionGeneration,
                  overflow: false,
                  flushedCount: fetches == 2 ? 2 : 0,
                ),
              ),
            );
          }
        };
        final store = SessionStoreController(
          machineSource: _MutableMachineSource([m1]),
          transportPool: pool,
        );
        gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            connectionGeneration: 1,
            phase: ConnectionPhase.connected,
          ),
        );
        gateway.emit(
          SessionSyncBoundary(
            machineId: m1.id,
            connectionGeneration: 1,
            readyForSnapshot: true,
            overflow: false,
          ),
        );
        await _pumpMicrotasks();
        store.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));
        store.openFullscreenPane(PaneKey(m1.id, 'p-1'));
        await store.resyncMachine(m1.id);
        await _pumpMicrotasks();
        if (closes) {
          final tombstone = store.closedPaneTombstones[PaneKey(m1.id, 'p-2')];
          expect(
            (tombstone?.displayName, tombstone?.workspaceLabel),
            ('tab 2', '#2 workspace 2'),
          );
        } else {
          expect(store.fullscreenPaneKey, PaneKey(m1.id, 'p-2'));
          expect(store.scopedWorkspaceKey, WorkspaceKey(m1.id, 'ws-3'));
          expect(store.closedPaneTombstones, isEmpty);
        }
        await store.dispose();
        await pool.dispose();
      }

      // 3) Live reconcile preserves newer user setScopedWorkspace(ws-1) after in-flight pane_moved
      final gateway3 = FakeTransportGateway();
      final pool3 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gateway3,
      );
      var fetches3 = 0;
      FetchSessionSnapshot? pending3;
      gateway3.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetches3++;
          if (fetches3 == 2) {
            pending3 = cmd;
            return;
          }
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(
                workspaces: workspaces,
                tabs: tabs,
                panes: [
                  ...initial.panes,
                  PaneInfo(
                    paneId: 'p-stay',
                    terminalId: 'term-stay',
                    workspaceId: 'ws-1',
                    tabId: 't-1',
                    focused: false,
                    agentStatus: AgentStatus.idle,
                    revision: 1,
                    agent: 'codex',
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
        }
      };
      final store3 = SessionStoreController(
        machineSource: _MutableMachineSource([m1]),
        transportPool: pool3,
        orphanReconcileDelay: Duration.zero,
      );
      gateway3.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gateway3.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      store3.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));
      store3.openFullscreenPane(PaneKey(m1.id, 'p-1'));

      void emit3(EventData event) => gateway3.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: EventEnvelope(event: event.kind, data: event),
        ),
      );
      emit3(
        const PaneAgentDetectedEvent(
          paneId: 'absent',
          workspaceId: 'ws-1',
          agent: 'claude',
        ),
      );
      await _pumpMicrotasks();
      expect(pending3, isNotNull);
      emit3(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-1',
          previousTabId: 't-1',
          pane: p2,
        ),
      );
      await _pumpMicrotasks();
      expect(store3.scopedWorkspaceKey, WorkspaceKey(m1.id, 'ws-2'));
      expect(store3.fullscreenPaneKey, PaneKey(m1.id, 'p-2'));
      store3.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));
      gateway3.emit(
        SessionSnapshotResponse(
          callId: pending3!.callId,
          machineId: m1.id,
          snapshot: _snapshot(
            workspaces: workspaces,
            tabs: tabs,
            panes: [
              ...initial.panes,
              PaneInfo(
                paneId: 'p-stay',
                terminalId: 'term-stay',
                workspaceId: 'ws-1',
                tabId: 't-1',
                focused: false,
                agentStatus: AgentStatus.idle,
                revision: 1,
                agent: 'codex',
              ),
            ],
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store3.scopedWorkspaceKey, WorkspaceKey(m1.id, 'ws-1'));
      expect(store3.fullscreenPaneKey, PaneKey(m1.id, 'p-2'));
      await store3.dispose();
      await pool3.dispose();
    });

    test('replay resolves move chain already closed in snapshot, excludes tombstones from move retargeting across endpoint edits, reconciles unpositioned buffered move into occupied tab, and prevents released agent name resurrection in tombstone', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
      final initial = _snapshot();
      final workspaces = [
        initial.workspaces.single,
        for (final n in [2, 3])
          WorkspaceInfo(
            workspaceId: 'ws-$n',
            number: n,
            label: 'workspace $n',
            focused: false,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 't-$n',
            agentStatus: AgentStatus.working,
          ),
      ];
      final tabs = [
        initial.tabs.single,
        for (final n in [2, 3])
          TabInfo(
            tabId: 't-$n',
            workspaceId: 'ws-$n',
            number: 1,
            label: 'tab $n',
            focused: false,
            paneCount: 1,
            agentStatus: AgentStatus.working,
          ),
      ];
      final p2 = initial.panes.single.copyWith(
        paneId: 'p-2',
        workspaceId: 'ws-2',
        tabId: 't-2',
        revision: 15,
      );
      final finalP2 = p2.copyWith(
        workspaceId: 'ws-3',
        tabId: 't-3',
        revision: 20,
      );

      // 1) Snapshot already reflects BOTH mixed move chain (p-1 -> p-2 -> p-2 in ws-3) AND final close!
      final gw1 = FakeTransportGateway();
      final pool1 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw1,
      );
      var fetches1 = 0;
      gw1.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetches1++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(
                workspaces: workspaces,
                tabs: tabs,
                panes: fetches1 == 1 ? initial.panes : const [],
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          if (fetches1 == 2) {
            for (final event in <EventData>[
              PaneMovedEvent(
                previousPaneId: 'p-1',
                previousWorkspaceId: 'ws-1',
                previousTabId: 't-1',
                pane: p2,
              ),
              PaneMovedEvent(
                previousPaneId: 'p-2',
                previousWorkspaceId: 'ws-2',
                previousTabId: 't-2',
                pane: finalP2,
              ),
              const PaneClosedEvent(paneId: 'p-2', workspaceId: 'ws-3'),
            ]) {
              gw.emit(
                EventReceived(
                  machineId: m1.id,
                  connectionGeneration: cmd.connectionGeneration,
                  envelope: EventEnvelope(event: event.kind, data: event),
                ),
              );
            }
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetches1 == 2 ? 3 : 0,
              ),
            ),
          );
        }
      };
      final source1 = _MutableMachineSource([m1]);
      final store1 = SessionStoreController(
        machineSource: source1,
        transportPool: pool1,
      );
      gw1.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gw1.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      store1.expandPane(PaneKey(m1.id, 'p-1'));
      await store1.resyncMachine(m1.id);
      await _pumpMicrotasks();
      final tomb1 = store1.closedPaneTombstones[PaneKey(m1.id, 'p-2')];
      expect(
        (tomb1?.displayName, tomb1?.workspaceLabel),
        ('tab 3', '#3 workspace 3'),
      );
      expect(
        store1.closedPaneTombstones.containsKey(PaneKey(m1.id, 'p-1')),
        isFalse,
      );
      await store1.dispose();
      await pool1.dispose();

      // 2) Endpoint edit creates tombstone on focusedDetailPaneKey (p-1); replacement endpoint
      //    reusing p-1 and moving p-1 -> p-2 must NOT retarget tombstone or detail key!
      final gw2 = FakeTransportGateway();
      final pool2 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw2,
      );
      gw2.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(workspaces: workspaces, tabs: tabs),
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
      final source2 = _MutableMachineSource([m1]);
      final store2 = SessionStoreController(
        machineSource: source2,
        transportPool: pool2,
      );
      gw2.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gw2.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      store2.setFocusedDetailPane(PaneKey(m1.id, 'p-1'));
      store2.setScopedWorkspace(WorkspaceKey(m1.id, 'ws-1'));

      // Edit endpoint -> isolates retained tombstone independently of replacement pane IDs.
      source2.setMachines([m1.copyWith(host: '100.64.0.99')]);
      final tombKey2 = store2.focusedDetailPaneKey!;
      expect(tombKey2, isNot(PaneKey(m1.id, 'p-1')));
      expect(tombKey2.machineId, m1.id);
      expect(store2.closedPaneTombstones[tombKey2]?.displayName, 'main');

      // Replacement endpoint connects, opens live p-2 in dualRightPaneKey, and moves p-2 -> p-1.
      gw2.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 2,
          phase: ConnectionPhase.connected,
        ),
      );
      gw2.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 2,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      gw2.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 2,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p-1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 't-1',
              pane: p2,
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store2.focusedDetailPaneKey, tombKey2);
      expect(store2.closedPaneTombstones.containsKey(tombKey2), isTrue);

      // Live move on replacement endpoint onto ID 'p-1' keeps dualRightPaneKey independent of tombKey2;
      // dismissing tombKey2 leaves the live dualRightPaneKey untouched!
      store2.setDualRightPane(PaneKey(m1.id, 'p-2'));
      gw2.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 2,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p-2',
              previousWorkspaceId: 'ws-2',
              previousTabId: 't-2',
              pane: initial.panes.single.copyWith(revision: 30),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store2.dualRightPaneKey, PaneKey(m1.id, 'p-1'));
      expect(store2.focusedDetailPaneKey, tombKey2);
      store2.dismissTombstone(tombKey2);
      expect(store2.focusedDetailPaneKey, isNull);
      expect(store2.dualRightPaneKey, PaneKey(m1.id, 'p-1'));
      expect(store2.closedPaneTombstones, isEmpty);
      await store2.dispose();
      await pool2.dispose();

      // 3) Buffered move during sync into occupied tab lacking covering layout schedules follow-up reconcile
      final gw3 = FakeTransportGateway();
      final pool3 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw3,
      );
      var fetches3 = 0;
      gw3.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetches3++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(
                workspaces: workspaces,
                tabs: tabs,
                panes: [
                  initial.panes.single,
                  p2, // t-2 already occupied by p-2, and layouts is empty!
                ],
                layouts: const [],
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          if (fetches3 == 1) {
            gw.emit(
              EventReceived(
                machineId: m1.id,
                connectionGeneration: cmd.connectionGeneration,
                envelope: EventEnvelope(
                  event: EventKind.paneMoved,
                  data: PaneMovedEvent(
                    previousPaneId: 'p-1',
                    previousWorkspaceId: 'ws-1',
                    previousTabId: 't-1',
                    pane: initial.panes.single.copyWith(
                      workspaceId: 'ws-2',
                      tabId: 't-2',
                      revision: 5,
                    ),
                  ),
                ),
              ),
            );
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetches3 == 1 ? 1 : 0,
              ),
            ),
          );
        }
      };
      final store3 = SessionStoreController(
        machineSource: _MutableMachineSource([m1]),
        transportPool: pool3,
        orphanReconcileDelay: const Duration(milliseconds: 20),
      );
      gw3.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gw3.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(fetches3, 2);
      await store3.dispose();
      await pool3.dispose();

      // 4) Replayed PaneAgentReleasedEvent followed by PaneClosedEvent does NOT resurrect
      //    released AgentInfo.name in ClosedPaneTombstone.displayName.
      final gw4 = FakeTransportGateway();
      final pool4 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw4,
      );
      final namedAgent = AgentInfo(
        terminalId: 'term-1',
        agentStatus: AgentStatus.working,
        workspaceId: 'ws-1',
        tabId: 't-1',
        paneId: 'p-1',
        focused: true,
        revision: 1,
        name: 'SecretAgentName',
        agent: 'claude',
      );
      final barePane = PaneInfo(
        paneId: 'p-1',
        terminalId: 'term-1',
        workspaceId: 'ws-1',
        tabId: 't-1',
        focused: true,
        agentStatus: AgentStatus.working,
        revision: 1,
        title: 'zsh',
      );
      var fetches4 = 0;
      gw4.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetches4++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(
                tabs: [initial.tabs.single.copyWith(label: '')],
                panes: [barePane],
                agents: [namedAgent],
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          if (fetches4 == 2) {
            for (final event in const <EventData>[
              PaneAgentDetectedEvent(
                paneId: 'p-1',
                workspaceId: 'ws-1',
                released: true,
              ),
              PaneClosedEvent(paneId: 'p-1', workspaceId: 'ws-1'),
            ]) {
              gw.emit(
                EventReceived(
                  machineId: m1.id,
                  connectionGeneration: cmd.connectionGeneration,
                  envelope: EventEnvelope(event: event.kind, data: event),
                ),
              );
            }
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetches4 == 2 ? 2 : 0,
              ),
            ),
          );
        }
      };
      final store4 = SessionStoreController(
        machineSource: _MutableMachineSource([m1]),
        transportPool: pool4,
      );
      gw4.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gw4.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      store4.expandPane(PaneKey(m1.id, 'p-1'));
      await store4.resyncMachine(m1.id);
      await _pumpMicrotasks();
      final tomb4 = store4.closedPaneTombstones[PaneKey(m1.id, 'p-1')];
      expect(tomb4?.displayName, 'zsh');
      expect(tomb4?.isAgent, isFalse);
      await store4.dispose();
      await pool4.dispose();
    });

    test('replay handles pane_updated before absent-parent close, pane_updated between deferred move and close, layout becoming covering after buffered close, and deferred metadata across release/codex/AgentInfo.name/buffered workspace', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine('cccccccc-cccc-4ccc-8ccc-cccccccccccc');
      final initial = _snapshot();
      final ws3 = WorkspaceInfo(
        workspaceId: 'ws-3',
        number: 3,
        label: 'workspace 3',
        focused: false,
        paneCount: 1,
        tabCount: 1,
        activeTabId: 't-3',
        agentStatus: AgentStatus.working,
      );
      const t3 = TabInfo(
        tabId: 't-3',
        workspaceId: 'ws-3',
        number: 1,
        label: 'tab 3',
        focused: false,
        paneCount: 1,
        agentStatus: AgentStatus.working,
      );

      // A) Replaying pane_updated before tab_closed/workspace_closed cascades orphan in absent parent
      final gA = SessionGraph.fromSnapshot(
        _snapshot(workspaces: const [], tabs: const [], panes: const []),
      );
      final afterTabClose = gA
          .applyEvent(
            PaneUpdatedEvent(pane: initial.panes.single),
            isBufferReplay: true,
          )
          .reduceEvent(
            const TabClosedEvent(tabId: 't-1', workspaceId: 'ws-1'),
            isBufferReplay: true,
          );
      expect(afterTabClose.graph.panes, isEmpty);
      expect(afterTabClose.signals.removedPaneIds, ['p-1']);

      final afterWsClose = gA
          .applyEvent(
            PaneUpdatedEvent(pane: initial.panes.single),
            isBufferReplay: true,
          )
          .reduceEvent(
            const WorkspaceClosedEvent(workspaceId: 'ws-1'),
            isBufferReplay: true,
          );
      expect(afterWsClose.graph.panes, isEmpty);
      expect(afterWsClose.signals.removedPaneIds, ['p-1']);

      // B) Buffered pane_updated between deferred move & close + deferred release->codex->close + buffered workspace label
      final gwB = FakeTransportGateway();
      final poolB = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gwB,
      );
      var fetchesB = 0;
      gwB.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetchesB++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(
                panes: fetchesB == 1 ? initial.panes : const [],
                agents: fetchesB == 1
                    ? [
                        AgentInfo(
                          terminalId: 'term-1',
                          agentStatus: AgentStatus.working,
                          workspaceId: 'ws-1',
                          tabId: 't-1',
                          paneId: 'p-1',
                          focused: true,
                          revision: 1,
                          name: 'OriginalAgentName',
                          agent: 'claude',
                        ),
                      ]
                    : const [],
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          if (fetchesB == 2) {
            final movedP2 = initial.panes.single.copyWith(
              paneId: 'p-2',
              workspaceId: 'ws-3',
              tabId: 't-3',
              revision: 15,
            );
            for (final event in <EventData>[
              WorkspaceCreatedEvent(workspace: ws3),
              PaneMovedEvent(
                previousPaneId: 'p-1',
                previousWorkspaceId: 'ws-1',
                previousTabId: 't-1',
                pane: movedP2,
              ),
              const PaneAgentDetectedEvent(
                paneId: 'p-2',
                workspaceId: 'ws-3',
                released: true,
              ),
              const PaneAgentDetectedEvent(
                paneId: 'p-2',
                workspaceId: 'ws-3',
                agent: 'codex',
              ),
              PaneUpdatedEvent(
                pane: movedP2.copyWith(
                  agent: () => null,
                  displayAgent: () => null,
                  title: () => 'codex-updated',
                  revision: 16,
                ),
              ),
              const PaneClosedEvent(paneId: 'p-2', workspaceId: 'ws-3'),
            ]) {
              gw.emit(
                EventReceived(
                  machineId: m1.id,
                  connectionGeneration: cmd.connectionGeneration,
                  envelope: EventEnvelope(event: event.kind, data: event),
                ),
              );
            }
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetchesB == 2 ? 6 : 0,
              ),
            ),
          );
        }
      };
      final storeB = SessionStoreController(
        machineSource: _MutableMachineSource([m1]),
        transportPool: poolB,
      );
      gwB.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gwB.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      storeB.expandPane(PaneKey(m1.id, 'p-1'));
      await storeB.resyncMachine(m1.id);
      await _pumpMicrotasks();
      final tombB = storeB.closedPaneTombstones[PaneKey(m1.id, 'p-2')];
      expect(
        (tombB?.displayName, tombB?.workspaceLabel),
        ('codex-updated', '#3 workspace 3'),
      );
      await storeB.dispose();
      await poolB.dispose();

      // C) Cached AgentInfo.name preserved across deferred move -> close without release
      final gwC = FakeTransportGateway();
      final poolC = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gwC,
      );
      var fetchesC = 0;
      gwC.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetchesC++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(
                panes: fetchesC == 1 ? initial.panes : const [],
                agents: fetchesC == 1
                    ? [
                        AgentInfo(
                          terminalId: 'term-1',
                          agentStatus: AgentStatus.working,
                          workspaceId: 'ws-1',
                          tabId: 't-1',
                          paneId: 'p-1',
                          focused: true,
                          revision: 1,
                          name: 'NamedClaude',
                          agent: 'claude',
                        ),
                      ]
                    : const [],
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          if (fetchesC == 2) {
            for (final event in <EventData>[
              PaneMovedEvent(
                previousPaneId: 'p-1',
                previousWorkspaceId: 'ws-1',
                previousTabId: 't-1',
                pane: initial.panes.single.copyWith(
                  paneId: 'p-2',
                  workspaceId: 'ws-3',
                  tabId: 't-3',
                  revision: 15,
                ),
              ),
              const PaneClosedEvent(paneId: 'p-2', workspaceId: 'ws-3'),
            ]) {
              gw.emit(
                EventReceived(
                  machineId: m1.id,
                  connectionGeneration: cmd.connectionGeneration,
                  envelope: EventEnvelope(event: event.kind, data: event),
                ),
              );
            }
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetchesC == 2 ? 2 : 0,
              ),
            ),
          );
        }
      };
      final storeC = SessionStoreController(
        machineSource: _MutableMachineSource([m1]),
        transportPool: poolC,
      );
      gwC.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gwC.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      storeC.expandPane(PaneKey(m1.id, 'p-1'));
      await storeC.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(
        storeC.closedPaneTombstones[PaneKey(m1.id, 'p-2')]?.displayName,
        'NamedClaude',
      );
      await storeC.dispose();
      await poolC.dispose();

      // D) Layout arriving before buffered close removes extra pane applies desktop order once close makes layout covering
      final gwD = FakeTransportGateway();
      final poolD = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gwD,
      );
      final p2D = initial.panes.single.copyWith(
        paneId: 'p-2',
        workspaceId: 'ws-3',
        tabId: 't-3',
        revision: 1,
      );
      final p3D = initial.panes.single.copyWith(
        paneId: 'p-3',
        workspaceId: 'ws-3',
        tabId: 't-3',
        revision: 1,
      );
      gwD.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(
                workspaces: [initial.workspaces.single, ws3],
                tabs: [initial.tabs.single, t3],
                panes: [initial.panes.single, p2D, p3D],
              ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          for (final event in <EventData>[
            PaneMovedEvent(
              previousPaneId: 'p-1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 't-1',
              pane: initial.panes.single.copyWith(
                workspaceId: 'ws-3',
                tabId: 't-3',
                revision: 2,
              ),
            ),
            LayoutUpdatedEvent(
              layout: PaneLayoutSnapshot(
                workspaceId: 'ws-3',
                tabId: 't-3',
                zoomed: false,
                area: PaneLayoutRect(x: 0, y: 0, width: 120, height: 40),
                focusedPaneId: 'p-1',
                panes: [
                  PaneLayoutPane(
                    paneId: 'p-1',
                    focused: true,
                    rect: PaneLayoutRect(x: 0, y: 0, width: 60, height: 40),
                  ),
                  PaneLayoutPane(
                    paneId: 'p-2',
                    focused: false,
                    rect: PaneLayoutRect(x: 60, y: 0, width: 60, height: 40),
                  ),
                ],
                splits: const [],
              ),
            ),
            const PaneClosedEvent(paneId: 'p-3', workspaceId: 'ws-3'),
          ]) {
            gw.emit(
              EventReceived(
                machineId: m1.id,
                connectionGeneration: cmd.connectionGeneration,
                envelope: EventEnvelope(event: event.kind, data: event),
              ),
            );
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: 3,
              ),
            ),
          );
        }
      };
      final storeD = SessionStoreController(
        machineSource: _MutableMachineSource([m1]),
        transportPool: poolD,
      );
      gwD.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gwD.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      expect(
        storeD
            .stateFor(m1.id)
            ?.snapshot
            ?.panesForTab('t-3')
            .map((p) => p.paneId)
            .toList(),
        ['p-1', 'p-2'],
      );
      await storeD.dispose();
      await poolD.dispose();
    });

    test('deferred move->pane_updated->close preserves AgentInfo.name, endpoint tombstone PaneKey.isTombstone resists arbitrary pane_id collision, skipped WorkspaceReorderedEvent does not overwrite renamed label, and WorktreeRemovedEvent(workspace: null) preserves renamed label', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine('dddddddd-dddd-4ddd-8ddd-dddddddddddd');
      final initial = _snapshot();
      final ws1 = initial.workspaces.single;
      final namedAgent = AgentInfo(
        terminalId: 'term-1',
        agentStatus: AgentStatus.working,
        workspaceId: 'ws-1',
        tabId: 't-1',
        paneId: 'p-1',
        focused: true,
        revision: 1,
        name: 'NamedClaude',
        agent: 'claude',
      );

      // 1) Deferred move -> destination pane_updated -> close keeps NamedClaude
      // 2) Buffered rename -> skipped reorder -> worktree_removed(workspace: null) keeps renamed label
      final gw1 = FakeTransportGateway();
      final pool1 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw1,
      );
      var fetches1 = 0;
      gw1.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          fetches1++;
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: fetches1 == 1
                  ? _snapshot(panes: initial.panes, agents: [namedAgent])
                  : _snapshot(
                      workspaces: const [],
                      tabs: const [],
                      panes: const [],
                    ),
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          if (fetches1 == 2) {
            final movedP2 = initial.panes.single.copyWith(
              paneId: 'p-2',
              workspaceId: 'ws-1',
              tabId: 't-1',
              revision: 10,
            );
            for (final event in <EventData>[
              const WorkspaceRenamedEvent(
                workspaceId: 'ws-1',
                label: 'renamed-api',
              ),
              WorkspaceReorderedEvent(
                workspaceIds: const ['ws-1', 'ws-extra'],
                workspaces: [
                  ws1.copyWith(label: 'stale-reorder-label'),
                  ws1.copyWith(workspaceId: 'ws-extra', number: 2),
                ],
              ),
              PaneMovedEvent(
                previousPaneId: 'p-1',
                previousWorkspaceId: 'ws-1',
                previousTabId: 't-1',
                pane: movedP2,
              ),
              PaneUpdatedEvent(
                pane: movedP2.copyWith(
                  title: () => 'updated-title',
                  revision: 11,
                ),
              ),
              PaneMovedEvent(
                previousPaneId: 'p-2',
                previousWorkspaceId: 'ws-1',
                previousTabId: 't-1',
                pane: movedP2.copyWith(
                  paneId: 'p-3',
                  tabId: 't-2',
                  revision: 12,
                ),
                createdTab: initial.tabs.single.copyWith(
                  tabId: 't-2',
                  number: 2,
                  label: '',
                ),
                closedTabId: 't-1',
              ),
              const WorktreeRemovedEvent(
                workspaceId: 'ws-1',
                worktree: WorktreeInfo(
                  path: '/tmp/wt',
                  isBare: false,
                  isDetached: false,
                  isPrunable: false,
                  isLinkedWorktree: true,
                  label: 'wt',
                ),
                forced: false,
              ),
            ]) {
              gw.emit(
                EventReceived(
                  machineId: m1.id,
                  connectionGeneration: cmd.connectionGeneration,
                  envelope: EventEnvelope(event: event.kind, data: event),
                ),
              );
            }
          }
          gw.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetches1 == 2 ? 6 : 0,
              ),
            ),
          );
        }
      };
      final source1 = _MutableMachineSource([m1]);
      final store1 = SessionStoreController(
        machineSource: source1,
        transportPool: pool1,
      );
      gw1.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gw1.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      store1.expandPane(PaneKey(m1.id, 'p-1'));
      await store1.resyncMachine(m1.id);
      await _pumpMicrotasks();
      final tomb1 = store1.closedPaneTombstones[PaneKey(m1.id, 'p-3')];
      expect(
        (tomb1?.displayName, tomb1?.workspaceLabel),
        ('NamedClaude', '#1 renamed-api'),
      );

      // 3) Endpoint tombstone key isTombstone resists arbitrary replacement pane_id string collision
      final gw2 = FakeTransportGateway();
      final pool2 = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw2,
      );
      gw2.onCommand = (cmd, gw) {
        if (cmd is FetchSessionSnapshot) {
          gw.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: _snapshot(),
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
      final source2 = _MutableMachineSource([m1]);
      final store2 = SessionStoreController(
        machineSource: source2,
        transportPool: pool2,
      );
      gw2.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
        ),
      );
      gw2.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 1,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      store2.setFocusedDetailPane(PaneKey(m1.id, 'p-1'));
      source2.setMachines([m1.copyWith(host: '100.64.0.99')]);
      final tombKey2 = store2.focusedDetailPaneKey!;
      expect(tombKey2.isTombstone, isTrue);

      // Replacement endpoint creates & moves a pane whose string matches any arbitrary format
      gw2.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 2,
          phase: ConnectionPhase.connected,
        ),
      );
      gw2.emit(
        SessionSyncBoundary(
          machineId: m1.id,
          connectionGeneration: 2,
          readyForSnapshot: true,
          overflow: false,
        ),
      );
      await _pumpMicrotasks();
      store2.setDualRightPane(PaneKey(m1.id, 'p-live'));
      gw2.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 2,
          envelope: EventEnvelope(
            event: EventKind.paneMoved,
            data: PaneMovedEvent(
              previousPaneId: 'p-live',
              previousWorkspaceId: 'ws-1',
              previousTabId: 't-1',
              pane: initial.panes.single.copyWith(
                paneId: 'p-1#endpoint-tombstone-1',
                revision: 5,
              ),
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(
        store2.dualRightPaneKey,
        PaneKey(m1.id, 'p-1#endpoint-tombstone-1'),
      );
      expect(store2.dualRightPaneKey, isNot(tombKey2));

      // foldAllPanes() & second endpoint edit preserve existing tombstoneId on focusedDetailPaneKey!
      store2.foldAllPanes();
      expect(store2.closedPaneTombstones.containsKey(tombKey2), isTrue);
      expect(store2.focusedDetailPaneKey, tombKey2);
      source2.setMachines([m1.copyWith(host: '100.64.0.100')]);
      expect(store2.focusedDetailPaneKey, tombKey2);
      expect(store2.closedPaneTombstones.containsKey(tombKey2), isTrue);
      final dualTombKey2 = store2.dualRightPaneKey!;
      expect(dualTombKey2.isTombstone, isTrue);
      expect(dualTombKey2.paneId, 'p-1#endpoint-tombstone-1');
      expect(dualTombKey2, isNot(tombKey2));

      store2.dismissTombstone(tombKey2);
      expect(store2.focusedDetailPaneKey, isNull);
      expect(store2.dualRightPaneKey, dualTombKey2);
      expect(store2.closedPaneTombstones.containsKey(dualTombKey2), isTrue);

      await store1.dispose();
      await pool1.dispose();
      await store2.dispose();
      await pool2.dispose();
    });

    test('endpoint+name simultaneous edit captures previous hostShortName on tombstone, and buffered pane_updated before reflected cross-tab move avoids false liveBlockedCount', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine(
        'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
        name: 'OriginalHost',
        host: '100.64.0.10',
      );
      final initial = _snapshot();
      final destSnap = _snapshot(
        tabs: const [
          TabInfo(
            tabId: 't-1',
            workspaceId: 'ws-1',
            number: 1,
            label: 't1',
            focused: false,
            paneCount: 0,
            agentStatus: AgentStatus.idle,
          ),
          TabInfo(
            tabId: 't-2',
            workspaceId: 'ws-1',
            number: 2,
            label: 't2',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.working,
          ),
        ],
        panes: [
          initial.panes.single.copyWith(
            paneId: 'p-2',
            tabId: 't-2',
            agentStatus: AgentStatus.working,
            revision: 10,
          ),
        ],
      );

      final gw = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw,
      );
      var fetches = 0;
      gw.onCommand = (cmd, g) {
        if (cmd is FetchSessionSnapshot) {
          fetches++;
          g.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: fetches == 1 ? initial : destSnap,
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          if (fetches == 2) {
            for (final event in <EventData>[
              PaneUpdatedEvent(
                pane: initial.panes.single.copyWith(
                  agentStatus: AgentStatus.blocked,
                  revision: 2,
                ),
              ),
              PaneMovedEvent(
                previousPaneId: 'p-1',
                previousWorkspaceId: 'ws-1',
                previousTabId: 't-1',
                pane: destSnap.panes.single,
              ),
            ]) {
              g.emit(
                EventReceived(
                  machineId: m1.id,
                  connectionGeneration: cmd.connectionGeneration,
                  envelope: EventEnvelope(event: event.kind, data: event),
                ),
              );
            }
          }
          g.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetches == 2 ? 2 : 0,
              ),
            ),
          );
        }
      };
      final source = _MutableMachineSource([m1]);
      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
      );
      gw.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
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
      await _pumpMicrotasks();

      // Resync with buffered blocked PaneUpdatedEvent(p-1) + reflected PaneMovedEvent(p-1 -> p-2)
      await store.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(store.liveBlockedCount, 0);
      expect(store.stateFor(m1.id)?.snapshot?.paneById('p-1'), isNull);
      expect(store.stateFor(m1.id)?.snapshot?.paneById('p-2'), isNotNull);

      // Open p-2 then change BOTH name and endpoint host simultaneously -> tombstone retains 'OriginalHost'
      store.expandPane(PaneKey(m1.id, 'p-2'));
      source.setMachines([
        m1.copyWith(name: 'ReplacementHost', host: '100.64.0.99'),
      ]);
      final tombKey = store.expandedPaneKeys.single;
      expect(tombKey.isTombstone, isTrue);
      expect(
        store.closedPaneTombstones[tombKey]?.hostShortName,
        'OriginalHost',
      );

      await store.dispose();
      await pool.dispose();
    });

    test('display-only host rename during in-flight resync applies updated hostShortName to buffered tombstone', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final m1 = _machine(
        'ffffffff-ffff-4fff-8fff-ffffffffffff',
        name: 'BeforeRename',
        host: '100.64.0.10',
      );
      final initial = _snapshot();
      final gw = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw,
      );
      var fetches = 0;
      FetchSessionSnapshot? pendingFetch2;
      gw.onCommand = (cmd, g) {
        if (cmd is FetchSessionSnapshot) {
          fetches++;
          if (fetches == 2) {
            pendingFetch2 = cmd;
            return;
          }
          g.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: initial,
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          g.emit(
            SessionSyncCompleted(
              callId: cmd.callId,
              result: CompleteSessionSyncResult(
                machineId: cmd.machineId,
                connectionGeneration: cmd.connectionGeneration,
                overflow: false,
                flushedCount: fetches == 2 ? 1 : 0,
              ),
            ),
          );
        }
      };
      final source = _MutableMachineSource([m1]);
      final store = SessionStoreController(
        machineSource: source,
        transportPool: pool,
      );
      gw.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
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
      await _pumpMicrotasks();
      store.expandPane(PaneKey(m1.id, 'p-1'));

      final resyncFut = store.resyncMachine(m1.id);
      await _pumpMicrotasks();
      expect(pendingFetch2, isNotNull);

      // Display-only rename while resync snapshot fetch is still in flight
      source.setMachines([m1.copyWith(name: 'AfterRename')]);
      gw.emit(
        const EventReceived(
          machineId: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
          connectionGeneration: 1,
          envelope: EventEnvelope(
            event: EventKind.paneClosed,
            data: PaneClosedEvent(paneId: 'p-1', workspaceId: 'ws-1'),
          ),
        ),
      );
      gw.emit(
        SessionSnapshotResponse(
          callId: pendingFetch2!.callId,
          machineId: m1.id,
          snapshot: initial,
        ),
      );
      await resyncFut;
      await _pumpMicrotasks();
      expect(
        store.closedPaneTombstones[PaneKey(m1.id, 'p-1')]?.hostShortName,
        'AfterRename',
      );

      await store.dispose();
      await pool.dispose();
    });

    test('NAV-P5 Agents/Shells strict partitioning, empty workspace hiding, counts ignoring status filter, live promotion/demotion survival, and tombstone isAgent/agentKind', () async {
      final kv = InMemorySecureKeyValueStore();
      final knownHostRepo = SecureKnownHostRepository(store: kv);
      final gw = FakeTransportGateway();
      final pool = TransportPoolController(
        knownHostStore: knownHostRepo,
        gateway: gw,
      );
      final m1 = _machine(
        'abababab-1111-4111-8111-111111111111',
        name: 'host-a',
      );

      final snap = SessionSnapshot(
        version: '0.9.0',
        protocol: 22,
        workspaces: [
          WorkspaceInfo(
            workspaceId: 'ws-1',
            number: 1,
            label: 'api',
            focused: true,
            paneCount: 2,
            tabCount: 2,
            activeTabId: 't-1',
            agentStatus: AgentStatus.working,
          ),
          WorkspaceInfo(
            workspaceId: 'ws-2',
            number: 2,
            label: 'ops',
            focused: false,
            paneCount: 1,
            tabCount: 1,
            activeTabId: 't-3',
            agentStatus: AgentStatus.idle,
          ),
          WorkspaceInfo(
            workspaceId: 'ws-3',
            number: 3,
            label: 'empty',
            focused: false,
            paneCount: 0,
            tabCount: 0,
            activeTabId: '',
            agentStatus: AgentStatus.idle,
          ),
        ],
        tabs: const [
          TabInfo(
            tabId: 't-1',
            workspaceId: 'ws-1',
            number: 1,
            label: '  PR-14 review  ',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.working,
          ),
          TabInfo(
            tabId: 't-2',
            workspaceId: 'ws-1',
            number: 2,
            label: 'zsh-api',
            focused: false,
            paneCount: 1,
            agentStatus: AgentStatus.blocked,
          ),
          TabInfo(
            tabId: 't-3',
            workspaceId: 'ws-2',
            number: 1,
            label: '[free]',
            focused: true,
            paneCount: 1,
            agentStatus: AgentStatus.idle,
          ),
        ],
        panes: [
          PaneInfo(
            paneId: 'p-agent',
            terminalId: 'term-a',
            workspaceId: 'ws-1',
            tabId: 't-1',
            focused: true,
            agentStatus: AgentStatus.working,
            revision: 1,
            agent: 'claude',
          ),
          // Intentional trap: pane.agent and blocked status present, NO AgentInfo -> MUST stay Shell!
          PaneInfo(
            paneId: 'p-shell-1',
            terminalId: 'term-s1',
            workspaceId: 'ws-1',
            tabId: 't-2',
            focused: false,
            agentStatus: AgentStatus.blocked,
            revision: 1,
            agent: 'claude',
          ),
          PaneInfo(
            paneId: 'p-shell-2',
            terminalId: 'term-s2',
            workspaceId: 'ws-2',
            tabId: 't-3',
            focused: true,
            agentStatus: AgentStatus.idle,
            revision: 1,
          ),
        ],
        layouts: const [],
        agents: [
          AgentInfo(
            terminalId: 'term-a',
            agentStatus: AgentStatus.working,
            workspaceId: 'ws-1',
            tabId: 't-1',
            paneId: 'p-agent',
            focused: true,
            revision: 1,
            agent: 'claude',
          ),
        ],
      );

      gw.onCommand = (cmd, g) {
        if (cmd is FetchSessionSnapshot) {
          g.emit(
            SessionSnapshotResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              snapshot: snap,
            ),
          );
        } else if (cmd is CompleteSessionSync) {
          g.emit(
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

      final store = SessionStoreController(
        machineSource: _MutableMachineSource([m1]),
        transportPool: pool,
      );
      gw.emitState(
        MachineTransportState(
          machineId: m1.id,
          connectionGeneration: 1,
          phase: ConnectionPhase.connected,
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
      await _pumpMicrotasks();

      // Counts ignore agentStatusFilter and respect scopes cleanly.
      store.setAgentStatusFilter(AgentStatusFilter.done);
      expect(store.agentsCount, 1);
      expect(store.shellsCount, 2);
      expect(store.liveBlockedCount, 0);
      expect(store.liveBlockedAgents, isEmpty);

      // Empty workspace hiding per entityView: Agents sees only ws-1; Shells sees ws-1 + ws-2; ws-3 always hidden.
      expect(
        store
            .buildHostGroups(entityView: FeedEntityView.agents)
            .single
            .workspaces
            .map((w) => w.workspace.workspaceId),
        ['ws-1'],
      );
      expect(
        store
            .buildHostGroups(entityView: FeedEntityView.shells)
            .single
            .workspaces
            .map((w) => w.workspace.workspaceId),
        ['ws-1', 'ws-2'],
      );

      // Live promotion of p-shell-1 via pane_agent_detected updates counts, triage, and keeps navigation intact.
      final pShell1Key = PaneKey(m1.id, 'p-shell-1');
      store.openFullscreenPane(pShell1Key);
      expect(store.fullscreenPaneKey, pShell1Key);
      gw.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.paneAgentDetected,
            data: PaneAgentDetectedEvent(
              paneId: 'p-shell-1',
              workspaceId: 'ws-1',
              agent: 'codex',
              released: false,
            ),
          ),
        ),
      );
      await _pumpMicrotasks();
      expect(store.agentsCount, 2);
      expect(store.shellsCount, 1);
      expect(store.liveBlockedCount, 1);
      expect(store.liveBlockedAgents.single.key, pShell1Key);
      expect(store.fullscreenPaneKey, pShell1Key);
      expect(store.closedPaneTombstones, isEmpty);

      // Closing p-shell-1 captures isAgent: true, agentKind: AgentKind.codex, and verbatim TabInfo.label.
      gw.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.paneClosed,
            data: PaneClosedEvent(paneId: 'p-shell-1', workspaceId: 'ws-1'),
          ),
        ),
      );
      await _pumpMicrotasks();
      final tombAgent = store.closedPaneTombstones[pShell1Key];
      expect(tombAgent?.isAgent, isTrue);
      expect(tombAgent?.agentKind, AgentKind.codex);
      expect(tombAgent?.displayName, 'zsh-api');

      // Closing pure shell p-shell-2 captures isAgent: false and agentKind: null.
      final pShell2Key = PaneKey(m1.id, 'p-shell-2');
      store.expandPane(pShell2Key);
      gw.emit(
        EventReceived(
          machineId: m1.id,
          connectionGeneration: 1,
          envelope: const EventEnvelope(
            event: EventKind.paneClosed,
            data: PaneClosedEvent(paneId: 'p-shell-2', workspaceId: 'ws-2'),
          ),
        ),
      );
      await _pumpMicrotasks();
      final tombShell = store.closedPaneTombstones[pShell2Key];
      expect(tombShell?.isAgent, isFalse);
      expect(tombShell?.agentKind, isNull);
      expect(tombShell?.displayName, '[free]');

      await store.dispose();
      await pool.dispose();
    });

    test(
      'NAV-P7 live agents, staleHosts projection, workspace scope and resync',
      () async {
        final kv = InMemorySecureKeyValueStore();
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final gateway = FakeTransportGateway();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
        );
        final m1 = _machine(
          '11111111-1111-4111-8111-111111111111',
          name: 'Mac',
        );
        final m2 = _machine(
          '22222222-2222-4222-8222-222222222222',
          name: 'Linux',
          host: '100.64.0.20',
        );
        final source = _MutableMachineSource([m1, m2]);
        final snap = _snapshot(
          workspaces: [
            WorkspaceInfo(
              workspaceId: 'ws-1',
              number: 1,
              label: 'api',
              focused: true,
              paneCount: 2,
              tabCount: 2,
              activeTabId: 't-1',
              agentStatus: AgentStatus.blocked,
            ),
          ],
          panes: [
            PaneInfo(
              paneId: 'p-1',
              terminalId: 't1',
              workspaceId: 'ws-1',
              tabId: 't-1',
              focused: true,
              agentStatus: AgentStatus.blocked,
              revision: 1,
              agent: 'claude',
            ),
            PaneInfo(
              paneId: 'p-2',
              terminalId: 't2',
              workspaceId: 'ws-1',
              tabId: 't-2',
              focused: false,
              agentStatus: AgentStatus.idle,
              revision: 1,
              agent: 'codex',
            ),
          ],
        );
        final fetched = <String>[];
        gateway.onCommand = (cmd, gw) {
          if (cmd is FetchSessionSnapshot) {
            fetched.add(cmd.machineId);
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
        final store = SessionStoreController(
          machineSource: source,
          transportPool: pool,
        );
        for (final m in [m1, m2]) {
          gateway.emitState(
            MachineTransportState(
              machineId: m.id,
              connectionGeneration: 1,
              phase: ConnectionPhase.connected,
            ),
          );
          gateway.emit(
            SessionSyncBoundary(
              machineId: m.id,
              connectionGeneration: 1,
              readyForSnapshot: true,
              overflow: false,
            ),
          );
        }
        await _pumpMicrotasks();

        // Live agents: both hosts, blocked first; no stale hosts yet.
        expect(store.liveAgentsCount, 4);
        expect(store.liveAgents().first.pane.agentStatus, AgentStatus.blocked);
        expect(store.liveAgents(hostScope: m1.id), hasLength(2));
        expect(store.staleHosts, isEmpty);
        expect(store.hasLiveAgents(m1.id), isTrue);

        // A host that lost its connection keeps its snapshot: one stale row, no
        // live Agents, no blocked count.
        gateway.emitState(
          MachineTransportState(
            machineId: m2.id,
            connectionGeneration: 1,
            phase: ConnectionPhase.reconnecting,
          ),
        );
        await _pumpMicrotasks();
        expect(store.hasLiveAgents(m2.id), isFalse);
        expect(store.liveAgentsCount, 2);
        expect(store.liveBlockedCount, 1);
        expect(store.staleHosts.map((h) => h.machine.id), [m2.id]);

        // SCOPE WORKSPACE remembers the prior host scope; clearing restores it.
        store.setHostScope(m1.id);
        final ws = WorkspaceKey(m1.id, 'ws-1');
        store.scopeWorkspace(ws);
        expect(store.scopedWorkspaceKey, ws);
        expect(store.activeHostScope, m1.id);
        store.clearWorkspaceScope();
        expect(store.scopedWorkspaceKey, isNull);
        expect(store.activeHostScope, m1.id);

        store.setHostScope(null);
        store.scopeWorkspace(ws);
        store.clearWorkspaceScope();
        expect(store.activeHostScope, isNull);

        // setHostScope(null) clears the workspace scope.
        store.scopeWorkspace(ws);
        store.setHostScope(null);
        expect(store.scopedWorkspaceKey, isNull);

        // Resync: only connected hosts in live / syncError phase are eligible.
        expect(store.resyncEligibleMachineIds(), [m1.id]);
        fetched.clear();
        await store.resyncScope();
        expect(fetched, [m1.id]);
        fetched.clear();
        await store.resyncScope(hostScope: m2.id);
        expect(fetched, isEmpty);

        await store.dispose();
        await pool.dispose();
      },
    );
  });
}
