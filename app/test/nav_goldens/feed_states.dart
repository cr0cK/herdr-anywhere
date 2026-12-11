/// NAV.html states of the `/feed` family (lists, sheets, fullscreen, landscape
/// and tablet), built on the `FeedShellScreen` with the NAV-P4 fake gateway.
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/navigation/navigation.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import '../machines/harness_core.dart';
import 'shot.dart';

const _m1id = '11111111-1111-4111-8111-111111111111';
const _m2id = '22222222-2222-4222-8222-222222222222';
const _m3id = '33333333-3333-4333-8333-333333333333';
const _nasId = '44444444-4444-4444-8444-444444444444';

MachineProfile _machine(String id, String name, String host) => MachineProfile(
  id: id,
  name: name,
  host: host,
  port: 22,
  username: 'alexis',
  autoConnect: false,
  createdAt: DateTime.utc(2026, 11, 24),
);

final _hosts = {
  _m1id: _machine(_m1id, 'mbp-m3', 'mbp-m3.tail91a.ts.net'),
  _m2id: _machine(_m2id, 'linux-dev', 'linux-dev.tail91a.ts.net'),
  _m3id: _machine(_m3id, 'build-rig', 'build-rig.tail91a.ts.net'),
  _nasId: _machine(
    _nasId,
    'nas',
    'nas.tail91a.ts.net',
  ).copyWith(authMode: AuthMode.password, rememberPassword: true),
};

WorkspaceInfo _ws(
  String id,
  int number,
  String label,
  int panes,
  AgentStatus status, {
  WorkspaceWorktreeInfo? worktree,
}) => WorkspaceInfo(
  workspaceId: id,
  number: number,
  label: label,
  focused: number == 1,
  activeTabId: 'tab-$id',
  tabCount: 1,
  paneCount: panes,
  agentStatus: status,
  worktree: worktree,
);

TabInfo _tab(String wsId, int panes, AgentStatus status) => TabInfo(
  tabId: 'tab-$wsId',
  workspaceId: wsId,
  number: 1,
  label: '',
  focused: true,
  paneCount: panes,
  agentStatus: status,
);

PaneInfo _pane(
  String id,
  String wsId,
  String label,
  AgentStatus status, {
  int rev = 100,
  String? agent,
  String? title,
  String? cwd,
  Map<String, String> tokens = const {},
}) => PaneInfo(
  paneId: id,
  terminalId: 'term-$id',
  workspaceId: wsId,
  tabId: 'tab-$wsId',
  focused: false,
  label: label,
  title: title,
  cwd: cwd,
  revision: rev,
  agentStatus: status,
  agent: agent,
  tokens: tokens,
);

AgentInfo _agent(
  String paneId,
  String wsId,
  String name,
  String agent,
  AgentStatus status, {
  Map<String, String> tokens = const {},
}) => AgentInfo(
  paneId: paneId,
  terminalId: 'term-$paneId',
  workspaceId: wsId,
  tabId: 'tab-$wsId',
  focused: false,
  revision: 1,
  name: name,
  agent: agent,
  agentStatus: status,
  tokens: tokens,
);

/// Cached branches by workspace id (mbp-m3's `#1 api`).
const _branches = {'ws-1': 'feat/nav'};

/// Waits (bounded) until [done] holds, and throws when it never does: the
/// goldens depend on a real state, not on a fixed number of microtasks.
Future<void> _until(bool Function() done, String what) async {
  for (var i = 0; i < 2000 && !done(); i++) {
    await Future<void>.microtask(() {});
  }
  if (!done()) throw StateError('golden fixture: $what never happened');
}

const _api = WorkspaceWorktreeInfo(
  repoKey: 'herdr-api',
  repoRoot: '/Users/alexis/dev/herdr-api',
  repoName: 'herdr-api',
  checkoutPath: '/Users/alexis/dev/herdr-api-nav',
  isLinkedWorktree: true,
);

SessionSnapshot _snap(
  List<WorkspaceInfo> ws,
  List<PaneInfo> panes,
  List<AgentInfo> agents,
) => SessionSnapshot(
  protocol: 22,
  version: '0.9.0',
  workspaces: ws,
  tabs: [for (final w in ws) _tab(w.workspaceId, w.paneCount, w.agentStatus)],
  panes: panes,
  layouts: const [],
  agents: agents,
);

/// mbp-m3: `#1 api` (VRG-07 blocked, GCP migration impacts working, shells
/// `tests` and `[free]`) and `#2 mobile` (`updates` working, shell `1`).
SessionSnapshot _mbp() => _snap(
  [
    _ws('ws-1', 1, 'api', 4, AgentStatus.blocked, worktree: _api),
    _ws('ws-2', 2, 'mobile', 2, AgentStatus.working),
  ],
  [
    _pane(
      'p1',
      'ws-1',
      'VRG-07',
      AgentStatus.blocked,
      rev: 418,
      agent: 'claude',
      title: 'Allow Claude: cargo test --workspace --locked?',
      cwd: '~/dev/herdr-api-nav',
      tokens: const {'CI': 'ok', 'PR': '#42'},
    ),
    _pane(
      'p2',
      'ws-1',
      'GCP migration impacts',
      AgentStatus.working,
      rev: 412,
      agent: 'codex',
      title: 'Running adversarial diff review on NAV.md…',
      cwd: '~/dev/herdr-api-nav',
      tokens: const {'PR': '#42'},
    ),
    _pane(
      'p3',
      'ws-1',
      'tests',
      AgentStatus.done,
      title: '42 passed, 0 failed',
      cwd: '~/dev/herdr-api-nav',
    ),
    _pane(
      'p4',
      'ws-1',
      '[free]',
      AgentStatus.idle,
      rev: 204,
      cwd: '~/dev/herdr-api-nav',
      title: '~/dev/herdr-api-nav %',
    ),
    _pane(
      'p5',
      'ws-2',
      'updates',
      AgentStatus.working,
      rev: 310,
      agent: 'agy',
      title: 'flutter test test/session_store_test.dart',
      cwd: '~/dev/herdr-anywhere/app',
      tokens: const {'CI': 'run', 'PR': '#18'},
    ),
    _pane(
      'p6',
      'ws-2',
      '1',
      AgentStatus.idle,
      cwd: '~/dev/herdr-anywhere/app',
      title: '~/dev/herdr-anywhere/app %',
    ),
  ],
  [
    _agent(
      'p1',
      'ws-1',
      'VRG-07',
      'claude',
      AgentStatus.blocked,
      tokens: const {'CI': 'ok', 'PR': '#42'},
    ),
    _agent(
      'p2',
      'ws-1',
      'GCP migration impacts',
      'codex',
      AgentStatus.working,
      tokens: const {'PR': '#42'},
    ),
    _agent(
      'p5',
      'ws-2',
      'updates',
      'agy',
      AgentStatus.working,
      tokens: const {'CI': 'run', 'PR': '#18'},
    ),
  ],
);

/// linux-dev: `#1 prod` (agent `2` blocked) and `#3 ops` (shell `logs`).
SessionSnapshot _linux() => _snap(
  [
    _ws('ws-a', 1, 'prod', 1, AgentStatus.blocked),
    _ws('ws-b', 3, 'ops', 1, AgentStatus.idle),
  ],
  [
    _pane(
      'q1',
      'ws-a',
      '2',
      AgentStatus.blocked,
      rev: 109,
      agent: 'codex',
      title: 'Push annotated tag v0.2.0 to origin?',
      cwd: '~/release-pipeline',
      tokens: const {'CI': 'ok', 'CONFIRM': 'tag'},
    ),
    _pane(
      'q2',
      'ws-b',
      'logs',
      AgentStatus.idle,
      title: 'journalctl -u herdr -f',
    ),
  ],
  [
    _agent(
      'q1',
      'ws-a',
      '2',
      'codex',
      AgentStatus.blocked,
      tokens: const {'CI': 'ok', 'CONFIRM': 'tag'},
    ),
  ],
);

SessionSnapshot _buildRigStale() => _snap(
  [_ws('ws-c', 1, 'ci-runner', 1, AgentStatus.idle)],
  [
    _pane(
      'r1',
      'ws-c',
      'codex-ci',
      AgentStatus.idle,
      agent: 'codex',
      title: 'Cached output — reconnect to interact',
    ),
  ],
  [_agent('r1', 'ws-c', 'codex-ci', 'codex', AgentStatus.idle)],
);

SessionSnapshot _empty() => _snap(const [], const [], const []);

const _readTexts = <String, String>{
  'p1': '''\$ cargo test --workspace --locked
Compiling herdr-core v0.9.0
Compiling herdr-protocol v0.22.0
Finished `test` profile in 4.12s
Running unittests src/lib.rs
test transport::tests::mux_pool_ok ... ok
test session::tests::sync_boundary_ok ... ok

▶ APPROVAL REQUIRED [bash]
Command:
cargo test --workspace --locked -- --nocapture

Allow Claude to execute this command?
[y] Yes, allow once   [a] Always   [n] No, reject''',
  'p2': '''\$ codex exec --sandbox read-only "review NAV"
Reading docs/specs/NAV.md…
Reading docs/specs/SSH.md…

▶ ACTIVE STREAM
✓ _pendingFlushEvents collected while syncing
✓ syncAttemptId ownership across await
✓ PaneInfo.revision monotonic replay
✓ workspace_updated multi-agent blocked drift
… checking GCP Cloud Run webhook timeout impacts''',
  'p4': '''\$ git status -sb
## feat/nav...origin/feat/nav
M lib/src/navigation/feed_shell_screen.dart
M lib/src/session/session_store_controller.dart
\$ flutter test test/session_store_test.dart
00:02 +42: All tests passed!
\$ _''',
  'q1': '''~/release-pipeline · main · ci:ok · rev:109
\$ herdr release --tag v0.2.0 --dry-run
[ok] working tree clean
[ok] checks passed (184/184)
[ok] changelog generated

▶ CONFIRMATION REQUIRED
Push annotated tag v0.2.0 to origin?
  ❯ 1. Yes, push tag and trigger release
    2. Abort release''',
};

final class _FeedPlugin implements PluginExtension {
  @override
  String get pluginId => 'herdr-greenlight';
  @override
  String get displayName => 'herdr-greenlight';
  @override
  String? get badgeLabel => null;
  @override
  void onOpen(
    BuildContext context, {
    required String machineId,
    required InstalledPluginInfo plugin,
  }) {}
}

final class FeedFx {
  FeedFx(List<String> machineIds)
    : kvStore = InMemorySecureKeyValueStore({
        machinesStorageKey: jsonEncode({
          'schemaVersion': 1,
          'machines': [for (final id in machineIds) _hosts[id]!.toJson()],
          'quarantined': const <Object?>[],
        }),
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
      credentialRepository: SecureCredentialRepository(store: kvStore),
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
    gateway.onCommand = _onCommand;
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

  final snapshots = <String, SessionSnapshot>{};
  final Set<String> failSnapshot = {};
  final Set<String> holdSnapshot = {};
  final List<OpenPaneSubscription> openStreams = [];
  bool failReads = false;
  bool parseFailReads = false;
  bool _initialized = false;

  void _onCommand(TransportCommand cmd, FakeTransportGateway gw) {
    if (cmd is FetchSessionSnapshot) {
      if (holdSnapshot.contains(cmd.machineId)) return;
      final snap = snapshots[cmd.machineId];
      if (snap != null && !failSnapshot.contains(cmd.machineId)) {
        gw.emit(
          SessionSnapshotResponse(
            callId: cmd.callId,
            machineId: cmd.machineId,
            snapshot: snap,
          ),
        );
      } else {
        gw.emit(
          SessionSnapshotResponse(
            callId: cmd.callId,
            machineId: cmd.machineId,
            transportError: const HerdrTransportError(
              kind: HerdrTransportErrorKind.timeout,
              message: 'session.snapshot timed out after 3 retries.',
              isRetryable: true,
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
    } else if (cmd is ReadPaneOutput) {
      if (parseFailReads) {
        gw.emit(
          PaneReadResponse(
            callId: cmd.callId,
            machineId: cmd.machineId,
            parseError: const PreviewParseError('bad field'),
          ),
        );
      } else if (failReads) {
        gw.emit(
          PaneReadResponse(
            callId: cmd.callId,
            machineId: cmd.machineId,
            transportError: const HerdrTransportError(
              kind: HerdrTransportErrorKind.timeout,
              message: 'preview timeout',
              isRetryable: true,
            ),
          ),
        );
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
              text:
                  _readTexts[cmd.paneId] ??
                  'line1 from ${cmd.paneId}\nline2 ok',
              revision: 100,
              truncated: false,
            ),
          ),
        );
      }
    } else if (cmd is OpenPaneSubscription) {
      openStreams.add(cmd);
      final gen =
          cmd.expectedConnectionGeneration ??
          pool.stateFor(cmd.machineId).connectionGeneration;
      gw.emit(
        PaneSubscriptionOpenResult(
          callId: cmd.callId,
          machineId: cmd.machineId,
          connectionGeneration: gen,
          streamGeneration: cmd.streamGeneration,
        ),
      );
      gw.emit(
        PaneSubscriptionEventNotification(
          PaneSubscriptionStarted(
            machineId: cmd.machineId,
            connectionGeneration: gen,
            streamGeneration: cmd.streamGeneration,
          ),
        ),
      );
    } else if (cmd is SendRpc && cmd.request.method == 'plugin.list') {
      gw.emit(
        RpcResponse(
          callId: cmd.callId,
          machineId: cmd.machineId,
          success: HerdrSuccessResponse(
            id: cmd.request.id,
            result: PluginListResult(
              plugins: cmd.machineId == _m1id
                  ? [
                      InstalledPluginInfo(
                        pluginId: 'herdr-greenlight',
                        name: 'herdr-greenlight',
                        version: '0.2.0',
                        manifestPath: '/tmp/plugin.toml',
                        pluginRoot: '/tmp',
                        enabled: true,
                        description: 'PR & CI status',
                      ),
                    ]
                  : const [],
            ).toJson(),
          ),
        ),
      );
    }
  }

  Future<void> connect(String id, SessionSnapshot snap, {int gen = 1}) async {
    snapshots[id] = snap;
    if (!_initialized) {
      _initialized = true;
      await machineController.initialize();
    }
    gateway.emitState(
      MachineTransportState(
        machineId: id,
        phase: ConnectionPhase.connected,
        serverVersion: '0.9.0',
        connectionGeneration: gen,
        intent: ConnectionIntent.manualActive,
      ),
    );
    gateway.emit(
      SessionSyncBoundary(
        machineId: id,
        connectionGeneration: gen,
        readyForSnapshot: true,
        overflow: false,
      ),
    );
    final syncs = !failSnapshot.contains(id) && !holdSnapshot.contains(id);
    if (syncs) {
      await _until(
        () => sessionStore.stateFor(id)?.snapshot != null,
        'session sync of $id',
      );
    }
    // The cached `WorktreeInfo.branch` of a workspace arrives with a worktree
    // event (`NAV.md` §3), not with the snapshot.
    for (final ws in snap.workspaces) {
      final branch = _branches[ws.workspaceId];
      if (ws.worktree == null || branch == null || id != _m1id) continue;
      gateway.emit(
        EventReceived(
          machineId: id,
          connectionGeneration: gen,
          envelope: EventEnvelope(
            event: EventKind.worktreeOpened,
            data: WorktreeOpenedEvent(
              workspace: ws,
              worktree: WorktreeInfo(
                path: ws.worktree!.checkoutPath,
                isBare: false,
                isDetached: false,
                isPrunable: false,
                isLinkedWorktree: true,
                label: branch,
                branch: branch,
              ),
              alreadyOpen: true,
            ),
          ),
        ),
      );
    }
    if (syncs &&
        id == _m1id &&
        snap.workspaces.any(
          (w) => w.worktree != null && _branches.containsKey(w.workspaceId),
        )) {
      await _until(
        () =>
            sessionStore
                .stateFor(id)
                ?.snapshot
                ?.worktreeBranchesByWorkspaceId
                .containsKey('ws-1') ??
            false,
        'cached branch of $id',
      );
    }
  }

  Future<void> dispose() async {
    await paneStreams.dispose();
    await sessionStore.dispose();
    await machineController.dispose();
    await pool.dispose();
  }
}

PaneKey _k(String m, String p) => PaneKey(m, p);

Future<FeedFx> _feed(
  WidgetTester t,
  Size size,
  Brightness b, {
  List<String> ids = const [_m1id, _m2id],
  Map<String, SessionSnapshot>? snaps,
  void Function(FeedFx fx)? before,
  bool pump = true,
}) async {
  final fx = FeedFx(ids);
  addTearDown(fx.dispose);
  before?.call(fx);
  for (final id in ids) {
    final s =
        snaps?[id] ??
        switch (id) {
          _m1id => _mbp(),
          _m2id => _linux(),
          _ => _buildRigStale(),
        };
    await fx.connect(id, s);
  }
  if (pump) await _mount(t, fx, size, b);
  return fx;
}

Future<void> _mount(WidgetTester t, FeedFx fx, Size size, Brightness b) =>
    pumpShot(
      t,
      themed(
        b,
        FeedShellScreen(
          sessionStore: fx.sessionStore,
          machineController: fx.machineController,
          paneStreamCoordinator: fx.paneStreams,
          initialHostScope: null,
          onOpenHosts: () {},
        ),
      ),
      size,
      b,
    );

Future<void> _hostsShot(WidgetTester t, Brightness b, Size size) async {
  final linux = _linux();
  final fx = await _feed(
    t,
    size,
    b,
    ids: [_m1id, _m2id, _m3id],
    snaps: {
      _m2id: _snap([linux.workspaces.first], [linux.panes.first], linux.agents),
    },
    pump: false,
  );
  fx.gateway.emitState(
    MachineTransportState(
      machineId: _m3id,
      phase: ConnectionPhase.awaitingAuthCheck,
      intent: ConnectionIntent.manualActive,
      authCheck: AuthCheckState(
        handshakeId: 3,
        authUrl: 'https://login.tailscale.com/a/abc',
        startedAt: DateTime.utc(2026, 11, 24),
      ),
    ),
  );
  await _mountHosts(t, b, size, fx, plugins: [_FeedPlugin()]);
}

Future<void> _mountHosts(
  WidgetTester t,
  Brightness b,
  Size size,
  FeedFx fx, {
  List<PluginExtension> plugins = const [],
}) => pumpShot(
  t,
  themed(
    b,
    HostsScreen(
      sessionStore: fx.sessionStore,
      machineController: fx.machineController,
      pluginRegistry: PluginExtensionRegistry(plugins),
      onOpenFeed: (_) {},
      onManageHosts: () {},
      onTriage: (_, _) async {},
    ),
  ),
  size,
  b,
);

Future<void> _tapText(WidgetTester t, String text) async {
  await t.tap(find.text(text).first);
  await t.pumpAndSettle();
}

/// Taps the header popover tab [label] (not the same-named switch-bar tab).
Future<void> _popover(WidgetTester t, String label) async {
  await t.tap(
    find.descendant(
      of: find.byType(HerdrPopoverButton),
      matching: find.text(label),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _full(WidgetTester t, FeedFx fx, String m, String p) async {
  fx.sessionStore.openFullscreenPane(_k(m, p));
  await t.pumpAndSettle();
}

/// Session snapshots of the feed fixtures, for the `/hosts/manage` goldens: no
/// blocked Agent on mbp-m3 and Prod API, two on Linux Devbox, so `!2` (live
/// blocked Agents, `NAV.md` §4.2) shows with a single `BLK` chip (`BLK 2`; the
/// mockup's `!2` next to `BLK 1` cannot both hold with live-blocked counting).
Map<int, SessionSnapshot> goldenSnapshots() => {
  1: _buildRigStale(),
  2: _linuxTwoBlocked(),
  3: _buildRigStale(),
};

SessionSnapshot _linuxTwoBlocked() {
  final base = _linux();
  return _snap(
    base.workspaces,
    [
      ...base.panes,
      _pane(
        'q3',
        'ws-a',
        '3',
        AgentStatus.blocked,
        agent: 'claude',
        title: 'Run database migration?',
        cwd: '~/release-pipeline',
      ),
    ],
    [...base.agents, _agent('q3', 'ws-a', '3', 'claude', AgentStatus.blocked)],
  );
}

/// Answers the session sync of every `FetchSessionSnapshot` on [gw] from
/// [byMachine] (machine id to snapshot).
void serveSessionSnapshots(
  FakeTransportGateway gw,
  Map<String, SessionSnapshot> byMachine,
) {
  gw.onCommand = (cmd, gw) {
    if (cmd is FetchSessionSnapshot && byMachine[cmd.machineId] != null) {
      gw.emit(
        SessionSnapshotResponse(
          callId: cmd.callId,
          machineId: cmd.machineId,
          snapshot: byMachine[cmd.machineId],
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
}

final feedStates = <NavState>[
  NavState('FEED-BY-WS', portrait, (t, b, sz) async {
    await _feed(t, sz, b);
  }),
  NavState('FEED-SHELLS', portrait, (t, b, sz) async {
    await _feed(t, sz, b);
    await _tapText(t, 'SHELLS (4)');
  }),
  NavState('FEED-SCOPED-HOST', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    fx.sessionStore.setHostScope(_m1id);
    await t.pumpAndSettle();
  }),
  NavState('FEED-SCOPED-WS', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    fx.sessionStore.setHostScope(_m1id);
    fx.sessionStore.scopeWorkspace(const WorkspaceKey(_m1id, 'ws-1'));
    await t.pumpAndSettle();
  }),
  NavState('WS-DETAIL', portrait, (t, b, sz) async {
    await _feed(t, sz, b);
    await _tapText(t, '#1 api');
  }),
  NavState('WS-DETAIL-SCOPED', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    fx.sessionStore.setHostScope(_m1id);
    fx.sessionStore.scopeWorkspace(const WorkspaceKey(_m1id, 'ws-1'));
    await t.pumpAndSettle();
    final bar = find.byType(HerdrTelemetryBar);
    await t.tapAt(t.getTopLeft(bar) + const Offset(40, 16));
    await t.pumpAndSettle();
  }),
  NavState('FEED-SYNCING', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b, ids: [_m1id]);
    fx.sessionStore.setHostScope(_m1id);
    fx.holdSnapshot.add(_m1id);
    fx.gateway.emitState(
      const MachineTransportState(
        machineId: _m1id,
        phase: ConnectionPhase.connected,
        serverVersion: '0.9.0',
        connectionGeneration: 2,
        intent: ConnectionIntent.manualActive,
      ),
    );
    fx.gateway.emit(
      const SessionSyncBoundary(
        machineId: _m1id,
        connectionGeneration: 2,
        readyForSnapshot: true,
        overflow: false,
      ),
    );
    await t.pump(const Duration(milliseconds: 50));
  }),
  NavState('FEED-SYNC-ERR', portrait, (t, b, sz) async {
    final fx = FeedFx([_m2id]);
    addTearDown(fx.dispose);
    fx.failSnapshot.add(_m2id);
    await fx.connect(_m2id, _linux());
    await _mount(t, fx, sz, b);
  }),
  NavState('FEED-STALE', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b, ids: [_m3id]);
    fx.sessionStore.setHostScope(_m3id);
    fx.gateway.emitState(
      MachineTransportState(
        machineId: _m3id,
        phase: ConnectionPhase.reconnecting,
        connectionGeneration: 1,
        attempt: 3,
        nextRetryAt: DateTime.utc(2026, 11, 24, 14, 22, 4),
        intent: ConnectionIntent.manualActive,
      ),
    );
    await t.pumpAndSettle();
  }),
  NavState('NAV-HOME-EMPTY', portrait, (t, b, sz) async {
    await _feed(t, sz, b, snaps: {_m1id: _empty(), _m2id: _empty()});
  }),
  const NavState('NAV-HOSTS', portrait, _hostsShot),
  const NavState('NAV-HOSTS-LAND', landscape, _hostsShot),
  NavState('NAV-HOSTS-STALE', portrait, (t, b, sz) async {
    final fx = FeedFx([_m1id, _m3id, _nasId]);
    addTearDown(fx.dispose);
    fx.kvStore.setRawValue(credentialsStorageKey, '{');
    await fx.connect(_m1id, _mbp());
    await fx.connect(_m3id, _buildRigStale());
    fx.gateway.emitState(
      MachineTransportState(
        machineId: _m3id,
        phase: ConnectionPhase.reconnecting,
        connectionGeneration: 1,
        attempt: 3,
        nextRetryAt: DateTime.utc(2026, 11, 24, 14, 22, 4),
        intent: ConnectionIntent.manualActive,
      ),
    );
    await _mountHosts(t, b, sz, fx);
  }),
  NavState('NAV-TRIAGE', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b, ids: [_m1id, _m2id, _m3id]);
    fx.gateway.emitState(
      MachineTransportState(
        machineId: _m3id,
        phase: ConnectionPhase.reconnecting,
        connectionGeneration: 1,
        attempt: 3,
        nextRetryAt: DateTime.utc(2026, 11, 24, 14, 22, 4),
        intent: ConnectionIntent.manualActive,
      ),
    );
    await t.pumpAndSettle();
    await _popover(t, '!2');
  }),
  NavState('NAV-TRIAGE-EMPTY', portrait, (t, b, sz) async {
    await _feed(t, sz, b, snaps: {_m1id: _empty(), _m2id: _empty()});
    await _popover(t, '!0');
  }),
  NavState('FEED-INLINE-OPEN', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    fx.sessionStore.expandPane(_k(_m1id, 'p1'));
    fx.sessionStore.expandPane(_k(_m1id, 'p2'));
    await t.pumpAndSettle();
  }),
  NavState('TERM-FULL-PREVIEW', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p1');
  }),
  NavState('TERM-FULL-NEXT', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p2');
  }),
  NavState('TERM-NEXT-BLK', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m2id, 'q1');
  }),
  NavState('TERM-FULL-TRM', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p1');
  }),
  NavState('TERM-STREAM-DEGRADED', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p1');
    final cmd = fx.openStreams.lastWhere(
      (c) => c.subscriptions.any(
        (s) => s is PaneAgentStatusChangedSubscription && s.paneId == 'p1',
      ),
    );
    fx.gateway.emit(
      PaneSubscriptionEventNotification(
        PaneSubscriptionError(
          machineId: _m1id,
          connectionGeneration: 1,
          streamGeneration: cmd.streamGeneration,
          error: const HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: 'stream dropped',
            isRetryable: true,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }),
  NavState('TERM-FULL-SHELL', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p4');
  }),
  NavState('TERM-RAW-MODE', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p4');
  }),
  NavState('NAV-PANE-PREVIEW-ERROR', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p1');
    fx.parseFailReads = true;
    // The visible pane refreshes itself every 2s.
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
  }),
  NavState('TERM-PANE-CLOSED', portrait, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _full(t, fx, _m1id, 'p1');
    fx.sessionStore.markPaneClosed(_k(_m1id, 'p1'));
    await t.pumpAndSettle();
  }),
  NavState('LAND-FEED-SPLIT', landscape, (t, b, sz) async {
    await _feed(t, sz, b);
  }),
  NavState('LAND-TERM-FULL', landscape, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    fx.sessionStore.setFocusedDetailPane(_k(_m1id, 'p4'));
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('Expand terminal full width'));
    await t.pumpAndSettle();
  }),
  NavState('TAB-MASTER-DETAIL', tablet, (t, b, sz) async {
    await _feed(t, sz, b);
  }),
  NavState('TAB-DUAL-TERM', tablet, (t, b, sz) async {
    final fx = await _feed(t, sz, b);
    await _tapText(t, 'SPLIT 2');
    fx.sessionStore.setDualRightPane(_k(_m1id, 'p4'));
    await t.pumpAndSettle();
  }),
];
