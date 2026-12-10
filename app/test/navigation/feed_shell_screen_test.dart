import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:dartssh2/dartssh2.dart' show SSHKeyPair;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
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
import '../support/mock_ssh_server.dart';
import '../transport/mock_ssh_integration_test.dart'
    show realShellExecHandler, startMockHerdrSocket;
import 'nav_icon_finders.dart';

const String _fp1 = 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const String _fp2 = 'SHA256:9xR4mN2qV8pL0wT5kY1bF7cZ3hD6gJ8sE4uA2vP1nM0';

MachineProfile _machine({
  required String id,
  required String name,
  required String host,
  String? sessionName,
}) {
  return MachineProfile(
    id: id,
    name: name,
    host: host,
    port: 22,
    username: 'alexis',
    sessionName: sessionName,
    autoConnect: false,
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
  String activeTabId = 'tab-1',
  AgentStatus status = AgentStatus.idle,
  int tabCount = 1,
  int paneCount = 1,
  WorkspaceWorktreeInfo? worktree,
}) {
  return WorkspaceInfo(
    workspaceId: id,
    number: number,
    label: label,
    focused: number == 1,
    activeTabId: activeTabId,
    tabCount: tabCount,
    paneCount: paneCount,
    agentStatus: status,
    worktree: worktree,
  );
}

TabInfo _tab({
  required String id,
  required String wsId,
  required int number,
  required String label,
  bool focused = false,
  int paneCount = 1,
  AgentStatus status = AgentStatus.idle,
}) {
  return TabInfo(
    tabId: id,
    workspaceId: wsId,
    number: number,
    label: label,
    focused: focused,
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
  String? cwd,
  String? title,
  Map<String, String> tokens = const <String, String>{},
  Map<String, String> stateLabels = const <String, String>{},
}) {
  return PaneInfo(
    paneId: id,
    terminalId: 'term-$id',
    workspaceId: wsId,
    tabId: tabId,
    focused: focused,
    label: label,
    title: title,
    cwd: cwd,
    revision: revision,
    agentStatus: status,
    tokens: tokens,
    stateLabels: stateLabels,
  );
}

AgentInfo _agent({
  required String paneId,
  required String wsId,
  required String tabId,
  required String name,
  AgentStatus status = AgentStatus.idle,
  Map<String, String> tokens = const <String, String>{},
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
    tokens: tokens,
  );
}

final class _TestPluginExtension implements PluginExtension {
  _TestPluginExtension({
    required this.pluginId,
    required this.displayName,
    this.badgeLabel,
    this.onOpenCallback,
  });

  @override
  final String pluginId;

  @override
  final String displayName;

  @override
  final String? badgeLabel;

  final void Function(String machineId, InstalledPluginInfo plugin)?
  onOpenCallback;

  @override
  void onOpen(
    BuildContext context, {
    required String machineId,
    required InstalledPluginInfo plugin,
  }) {
    onOpenCallback?.call(machineId, plugin);
  }
}

final class _FeedTestHarness {
  _FeedTestHarness({
    required List<MachineProfile> machines,
    List<KnownHostPin> pins = const <KnownHostPin>[],
    Map<String, SessionSnapshot> initialSnapshots = const {},
    Map<String, List<InstalledPluginInfo>> pluginsByMachine = const {},
    DateTime Function()? now,
  }) : kvStore = InMemorySecureKeyValueStore({
         machinesStorageKey: _encodeMachines(machines),
         if (pins.isNotEmpty) knownHostsStorageKey: _encodeKnownHosts(pins),
       }),
       gateway = FakeTransportGateway(),
       storeLock = AsyncStoreMutex(),
       nowFn = now ?? (() => DateTime.utc(2026, 11, 24, 14, 22, 0)) {
    machineRepo = SecureMachineRepository(store: kvStore);
    knownHostRepo = SecureKnownHostRepository(store: kvStore);
    pool = TransportPoolController(
      knownHostStore: knownHostRepo,
      gateway: gateway,
      machineRepository: machineRepo,
      credentialRepository: SecureCredentialRepository(store: kvStore),
      keyRepository: SecureKeyRepository(store: kvStore),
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
    sessionStore = SessionStoreController(
      machineSource: machineController,
      transportPool: pool,
      now: nowFn,
      snapshotRetryDelay: (_) => Duration.zero,
      overflowRetryDelay: Duration.zero,
    );

    gateway.onCommand = (cmd, gw) {
      if (cmd is FetchSessionSnapshot) {
        if (holdSnapshotMachines.contains(cmd.machineId)) {
          return;
        }
        final snap = nextSnapshots[cmd.machineId];
        if (snap != null) {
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
                message: 'session.snapshot timed out',
                isRetryable: true,
              ),
            ),
          );
        }
      } else if (cmd is SendRpc && cmd.request.method == 'plugin.list') {
        final plugins = pluginsByMachine[cmd.machineId] ?? const [];
        gw.emit(
          RpcResponse(
            callId: cmd.callId,
            machineId: cmd.machineId,
            success: HerdrSuccessResponse(
              id: cmd.request.id,
              result: PluginListResult(plugins: plugins).toJson(),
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

    nextSnapshots.addAll(initialSnapshots);
  }

  final InMemorySecureKeyValueStore kvStore;
  final FakeTransportGateway gateway;
  final AsyncStoreMutex storeLock;
  late final SecureMachineRepository machineRepo;
  late final SecureKnownHostRepository knownHostRepo;
  late final TransportPoolController pool;
  late final MachineStorageCoordinator coordinator;
  late final MachineShellController machineController;
  late final SessionStoreController sessionStore;
  final DateTime Function() nowFn;
  final Map<String, SessionSnapshot> nextSnapshots =
      <String, SessionSnapshot>{};
  final Set<String> holdSnapshotMachines = <String>{};
  final Map<String, int> _genByMachine = <String, int>{};

  Future<void> initialize() async {
    await machineController.initialize();
  }

  Future<void> syncMachineLive(
    String machineId,
    SessionSnapshot snapshot,
  ) async {
    nextSnapshots[machineId] = snapshot;
    final gen = (_genByMachine[machineId] ?? 0) + 1;
    _genByMachine[machineId] = gen;
    gateway.emitState(
      MachineTransportState(
        machineId: machineId,
        phase: ConnectionPhase.connected,
        connectionGeneration: gen,
        serverVersion: '0.9.0',
      ),
    );
    gateway.emit(
      SessionSyncBoundary(
        machineId: machineId,
        connectionGeneration: gen,
        readyForSnapshot: true,
        overflow: false,
      ),
    );
    for (var i = 0; i < 16; i++) {
      await Future<void>.microtask(() {});
    }
  }

  void emitConnectedSyncing(String machineId) {
    final gen = (_genByMachine[machineId] ?? 0) + 1;
    _genByMachine[machineId] = gen;
    gateway.emitState(
      MachineTransportState(
        machineId: machineId,
        phase: ConnectionPhase.connected,
        connectionGeneration: gen,
        serverVersion: '0.9.0',
      ),
    );
    gateway.emit(
      SessionSyncBoundary(
        machineId: machineId,
        connectionGeneration: gen,
        readyForSnapshot: true,
        overflow: false,
      ),
    );
  }

  void emitTransportPhase(
    String machineId,
    ConnectionPhase phase, {
    HerdrTransportError? error,
    HostKeyChallenge? hostKeyChallenge,
    HostKeyMismatchDetails? mismatchDetails,
    AuthCheckState? authCheck,
    int attempt = 0,
    DateTime? nextRetryAt,
  }) {
    final gen = _genByMachine[machineId] ?? 0;
    gateway.emitState(
      MachineTransportState(
        machineId: machineId,
        phase: phase,
        connectionGeneration: gen,
        error: error,
        hostKeyChallenge: hostKeyChallenge,
        mismatchDetails: mismatchDetails,
        authCheck: authCheck,
        attempt: attempt,
        nextRetryAt: nextRetryAt,
      ),
    );
  }

  Future<void> dispose() async {
    await sessionStore.dispose();
    await machineController.dispose();
    await pool.dispose();
  }
}

/// The `×` (`close` icon cell) of the open feed sheet's title bar.
Finder _sheetClose() => find
    .descendant(
      of: find.byType(HerdrSectionHeader),
      matching: find.byType(HerdrTopBarIconCell),
    )
    .first;

/// Scopes the feed to a workspace the way a user does: tap its header (opens
/// `WS-DETAIL`), then the pinned `SCOPE WORKSPACE` footer. [label] is the old
/// ribbon label `<n>:<name>`.
Future<void> _scopeWsViaUi(WidgetTester tester, String label) async {
  final clear = find.descendant(
    of: find.byType(HerdrTelemetryBar),
    matching: find.byType(HerdrTopBarIconCell),
  );
  if (clear.evaluate().isNotEmpty) {
    await tester.tap(clear.first);
    await tester.pumpAndSettle();
  }
  final parts = label.split(':');
  await tester.tap(find.text('#${parts[0]} ${parts[1]}').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('SCOPE WORKSPACE'));
  await tester.pumpAndSettle();
}

Future<void> _sendCtrlR(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

/// `/feed` -> `/machines` the way the header offers it: host switcher footer.
Future<void> _openHostsFromFeed(WidgetTester tester) async {
  await tester.tap(find.byType(HerdrPopoverButton).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('MANAGE HOSTS'));
  await tester.pumpAndSettle();
}

Widget _buildThemedApp({required Brightness brightness, required Widget home}) {
  return MaterialApp(
    theme: HerdrTheme.light(),
    darkTheme: HerdrTheme.dark(),
    themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    themeAnimationDuration: Duration.zero,
    scrollBehavior: const HerdrScrollBehavior(),
    home: home,
  );
}

Future<void> _setViewport(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

final _m1 = _machine(
  id: '11111111-1111-4111-8111-111111111111',
  name: 'mbp-m3',
  host: 'mbp-m3.tail91a.ts.net',
  sessionName: 'default',
);

final _m2 = _machine(
  id: '22222222-2222-4222-8222-222222222222',
  name: 'linux-dev',
  host: 'linux-dev.tail91a.ts.net',
);

final _m3 = _machine(
  id: '33333333-3333-4333-8333-333333333333',
  name: 'build-rig',
  host: 'build-rig.tail91a.ts.net',
);

SessionSnapshot _sampleM1Snapshot() {
  return SessionSnapshot(
    protocol: 22,
    version: '0.9.0',
    focusedWorkspaceId: 'ws-1',
    focusedTabId: 'tab-1',
    focusedPaneId: 'pane-1',
    workspaces: [
      _ws(
        id: 'ws-1',
        number: 1,
        label: 'api',
        activeTabId: 'tab-1',
        status: AgentStatus.blocked,
        tabCount: 1,
        paneCount: 3,
        worktree: const WorkspaceWorktreeInfo(
          repoKey: 'herdr-api',
          repoRoot: '/Users/alexis/dev/herdr-api',
          repoName: 'herdr-api',
          checkoutPath: '/Users/alexis/dev/herdr-api-nav',
          isLinkedWorktree: true,
        ),
      ),
      _ws(
        id: 'ws-2',
        number: 2,
        label: 'mobile',
        activeTabId: 'tab-2',
        status: AgentStatus.working,
        tabCount: 1,
        paneCount: 2,
        worktree: const WorkspaceWorktreeInfo(
          repoKey: 'herdr-anywhere',
          repoRoot: '/Users/alexis/dev/herdr-anywhere',
          repoName: 'herdr-anywhere',
          checkoutPath: '/Users/alexis/dev/herdr-anywhere',
          isLinkedWorktree: false,
        ),
      ),
    ],
    tabs: [
      _tab(
        id: 'tab-1',
        wsId: 'ws-1',
        number: 1,
        label: '',
        focused: true,
        paneCount: 3,
        status: AgentStatus.blocked,
      ),
      _tab(
        id: 'tab-2',
        wsId: 'ws-2',
        number: 1,
        label: '',
        paneCount: 2,
        status: AgentStatus.working,
      ),
    ],
    panes: [
      _pane(
        id: 'pane-1',
        wsId: 'ws-1',
        tabId: 'tab-1',
        label: 'claude-1',
        focused: true,
        status: AgentStatus.blocked,
        revision: 418,
        title: 'Allow Claude: cargo test --workspace --locked?',
        cwd: '/Users/alexis/dev/herdr-api-nav',
        tokens: const {'PR': '#42', 'CI': 'ok'},
      ),
      _pane(
        id: 'pane-2',
        wsId: 'ws-1',
        tabId: 'tab-1',
        label: 'codex-review',
        status: AgentStatus.working,
        revision: 412,
        title: 'Running adversarial diff review on NAV.md…',
        tokens: const {'PR': '#42'},
      ),
      _pane(
        id: 'pane-3',
        wsId: 'ws-1',
        tabId: 'tab-1',
        label: 'test-watcher',
        status: AgentStatus.done,
        revision: 401,
        title: '42 passed, 0 failed',
      ),
      _pane(
        id: 'pane-4',
        wsId: 'ws-2',
        tabId: 'tab-2',
        label: 'claude-ui',
        status: AgentStatus.working,
        revision: 310,
        title: 'flutter test test/session_store_test.dart',
        tokens: const {'CI': 'run', 'PR': '#18'},
      ),
      _pane(
        id: 'pane-5',
        wsId: 'ws-2',
        tabId: 'tab-2',
        label: 'zsh',
        status: AgentStatus.idle,
        revision: 220,
        cwd: '/Users/alexis/dev/herdr-anywhere/app',
      ),
    ],
    layouts: const [],
    agents: [
      _agent(
        paneId: 'pane-1',
        wsId: 'ws-1',
        tabId: 'tab-1',
        name: 'claude-1',
        status: AgentStatus.blocked,
        tokens: const {'PR': '#42', 'CI': 'ok'},
      ),
      _agent(
        paneId: 'pane-2',
        wsId: 'ws-1',
        tabId: 'tab-1',
        name: 'codex-review',
        status: AgentStatus.working,
        tokens: const {'PR': '#42'},
      ),
      _agent(
        paneId: 'pane-3',
        wsId: 'ws-1',
        tabId: 'tab-1',
        name: 'test-watcher',
        status: AgentStatus.done,
      ),
      _agent(
        paneId: 'pane-4',
        wsId: 'ws-2',
        tabId: 'tab-2',
        name: 'claude-ui',
        status: AgentStatus.working,
        tokens: const {'CI': 'run', 'PR': '#18'},
      ),
    ],
  );
}

SessionSnapshot _sampleM2Snapshot() {
  return SessionSnapshot(
    protocol: 22,
    version: '0.9.0',
    focusedWorkspaceId: 'ws-m2-1',
    focusedTabId: 'tab-m2-1',
    focusedPaneId: 'pane-m2-1',
    workspaces: [
      _ws(
        id: 'ws-m2-1',
        number: 1,
        label: 'prod',
        activeTabId: 'tab-m2-1',
        status: AgentStatus.blocked,
        tabCount: 1,
        paneCount: 1,
        worktree: const WorkspaceWorktreeInfo(
          repoKey: 'release-pipeline',
          repoRoot: '/home/alexis/release-pipeline',
          repoName: 'release-pipeline',
          checkoutPath: '/home/alexis/release-pipeline',
          isLinkedWorktree: false,
        ),
      ),
    ],
    tabs: [
      _tab(
        id: 'tab-m2-1',
        wsId: 'ws-m2-1',
        number: 1,
        label: '',
        focused: true,
        status: AgentStatus.blocked,
      ),
    ],
    panes: [
      _pane(
        id: 'pane-m2-1',
        wsId: 'ws-m2-1',
        tabId: 'tab-m2-1',
        label: 'codex-deploy',
        focused: true,
        status: AgentStatus.blocked,
        revision: 99,
        title: 'Push annotated tag v0.2.0 to origin?',
        tokens: const {'CI': 'ok', 'CONFIRM': 'tag'},
      ),
    ],
    layouts: const [],
    agents: [
      _agent(
        paneId: 'pane-m2-1',
        wsId: 'ws-m2-1',
        tabId: 'tab-m2-1',
        name: 'codex-deploy',
        status: AgentStatus.blocked,
        tokens: const {'CI': 'ok', 'CONFIRM': 'tag'},
      ),
    ],
  );
}

SessionSnapshot _sampleM3StaleSnapshot() {
  return SessionSnapshot(
    protocol: 22,
    version: '0.9.0',
    workspaces: [
      _ws(
        id: 'ws-m3-1',
        number: 1,
        label: 'ci-runner',
        activeTabId: 'tab-m3-1',
        status: AgentStatus.blocked,
        tabCount: 1,
        paneCount: 1,
      ),
    ],
    tabs: [
      _tab(
        id: 'tab-m3-1',
        wsId: 'ws-m3-1',
        number: 1,
        label: '',
        status: AgentStatus.blocked,
      ),
    ],
    panes: [
      _pane(
        id: 'pane-m3-1',
        wsId: 'ws-m3-1',
        tabId: 'tab-m3-1',
        label: 'codex-ci',
        status: AgentStatus.blocked,
        revision: 77,
        title: 'Cached output — reconnect to interact',
      ),
    ],
    layouts: const [],
    agents: [
      _agent(
        paneId: 'pane-m3-1',
        wsId: 'ws-m3-1',
        tabId: 'tab-m3-1',
        name: 'codex-ci',
        status: AgentStatus.blocked,
      ),
    ],
  );
}

SessionSnapshot _emptySnapshot() {
  return SessionSnapshot(
    protocol: 22,
    version: '0.9.0',
    workspaces: const [],
    tabs: const [],
    panes: const [],
    layouts: const [],
    agents: const [],
  );
}

void main() {
  testWidgets(
    'classic SSH over a custom port reaches /feed and evicts edited endpoints',
    (tester) async {
      const password = 'integration password';
      const passphrase = 'integration passphrase';
      late SecureMachineRepository hosts;
      late SecureKnownHostRepository pins;
      late SecureCredentialRepository credentials;
      late SecureKeyRepository keys;
      late MockSshServer ssh;
      late MachineProfile remembered;
      late MachineProfile sessionOnly;
      late MachineProfile publicKey;
      late SshKeyEntry replacement;
      late SSHKeyPair replacementPair;
      late TransportPoolController pool;
      late String socketPath;

      TransportPoolController createPool() => TransportPoolController(
        knownHostStore: pins,
        machineRepository: hosts,
        credentialRepository: credentials,
        keyRepository: keys,
        gateway: InProcessTransportGateway(
          clientFactory: const Dartssh2ClientFactory(),
        ),
      );
      await tester.runAsync(() async {
        final kv = InMemorySecureKeyValueStore();
        hosts = SecureMachineRepository(store: kv);
        pins = SecureKnownHostRepository(store: kv);
        credentials = SecureCredentialRepository(store: kv);
        keys = SecureKeyRepository(store: kv);
        final dir = await Directory.systemTemp.createTemp('aut-p4-feed-');
        addTearDown(() => dir.delete(recursive: true));
        socketPath = '${dir.path}/herdr.sock';
        final herdr = await startMockHerdrSocket(
          socketPath,
          snapshot: _sampleM1Snapshot(),
        );
        addTearDown(herdr.close);

        Future<({SshKeyEntry entry, SSHKeyPair pair})> createKey(
          String name,
        ) async {
          final parsed = await const SshKeyCryptoService().generateEd25519(
            passphrase: passphrase,
          );
          final entry = SshKeyEntry(
            id: MachineProfile.generateUuidV4(),
            name: name,
            keyType: parsed.keyType,
            fingerprintSha256: parsed.fingerprintSha256,
            publicKeyAuthorized: parsed.publicKeyAuthorized,
            isEncrypted: true,
            hasStoredPassphrase: false,
            origin: SshKeyOrigin.generatedEd25519,
            createdAt: DateTime.utc(2026, 12, 1),
          );
          await keys.save(
            SshKeyRecord(entry: entry, privateKeyPem: parsed.privateKeyPem),
          );
          return (entry: entry, pair: parsed.keyPair);
        }

        final initial = await createKey('First Ed25519 key');
        final next = await createKey('Replacement Ed25519 key');
        replacement = next.entry;
        replacementPair = next.pair;
        ssh = MockSshServer(
          authMethods: const ['password', 'publickey'],
          password: password,
          authorizedKey: initial.pair.toPublicKey(),
          onExec: realShellExecHandler(),
        );
        await ssh.start();
        addTearDown(ssh.close);
        expect(ssh.port, isNot(22));

        MachineProfile profile(
          String name,
          String username, {
          bool remember = false,
          String? keyId,
        }) => MachineProfile.validated(
          name: name,
          host: '127.0.0.1',
          port: ssh.port,
          username: username,
          authMode: keyId == null ? AuthMode.password : AuthMode.privateKey,
          rememberPassword: remember,
          keyId: keyId,
          customSocketPath: socketPath,
          autoConnect: false,
        );

        remembered = profile('Remembered', 'saved-user', remember: true);
        sessionOnly = profile('Session only', 'session-user');
        publicKey = profile(
          'Encrypted key',
          'key-user',
          keyId: initial.entry.id,
        );
        for (final host in [remembered, sessionOnly, publicKey]) {
          await hosts.save(host);
        }
        pool = createPool();

        addTearDown(pool.dispose);
      });

      await _setViewport(tester, const Size(390, 780));
      await tester.pumpWidget(
        MyApp(
          initialRoute: '/feed',
          machineRepository: hosts,
          knownHostRepository: pins,
          transportPool: pool,
        ),
      );
      Future<void> waitFor(bool Function() condition) async {
        for (var attempt = 0; attempt < 160; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 60));
          if (condition()) return;
        }
        expect(
          condition(),
          isTrue,
          reason: 'Timed out waiting for transport and /feed',
        );
      }

      await waitFor(() => find.byType(FeedShellScreen).evaluate().isNotEmpty);
      final feed = tester.widget<FeedShellScreen>(find.byType(FeedShellScreen));
      final store = feed.sessionStore;
      final controller = feed.machineController;
      expect(
        ModalRoute.of(tester.element(find.byType(FeedShellScreen)))
            ?.settings
            .name,
        '/feed',
      );

      Future<void> connect(
        MachineProfile profile, {
        required String secret,
        required String label,
        bool start = true,
        bool firstUse = false,
        bool rememberPassword = false,
      }) async {
        store.setHostScope(profile.id);
        if (start) controller.connectInteractive(profile);

        if (firstUse) {
          final trust = find.text('Trust & Connect');
          await waitFor(() => trust.evaluate().isNotEmpty);
          await tester.ensureVisible(trust);
          await tester.tap(trust);
        }

        final field = find.byType(EditableText);
        final unlock = find.text('UNLOCK');
        await waitFor(
          () => field.evaluate().isNotEmpty || unlock.evaluate().isNotEmpty,
        );
        if (field.evaluate().isEmpty) {
          await tester.ensureVisible(unlock);
          await tester.tap(unlock);
          await waitFor(() => field.evaluate().isNotEmpty);
        }
        expect(tester.widget<EditableText>(field).obscureText, isTrue);
        await tester.enterText(field, secret);
        await tester.pump();
        if (rememberPassword) {
          final remember = find.widgetWithText(
            HerdrSwitch,
            'Remember password in Keychain/Keystore',
          );
          if (!tester.widget<HerdrSwitch>(remember).value) {
            await tester.ensureVisible(remember);
            await tester.tap(remember);
            await tester.pump();
          }
        }
        final action = find.descendant(
          of: find.byType(HerdrModalDialog),
          matching: find.text(label),
        );
        await tester.ensureVisible(action);
        await tester.tap(action);

        await waitFor(
          () => store.stateFor(profile.id)?.syncPhase == SessionSyncPhase.live,
        );

        await tester.pumpAndSettle();
        expect(find.text('claude-1'), findsOneWidget);
        expect(
          ModalRoute.of(tester.element(find.byType(FeedShellScreen)))
              ?.isCurrent,
          isTrue,
        );
      }

      Future<MachineProfile> editEndpoint(MachineProfile profile) async {
        final pane = PaneKey(profile.id, 'pane-1');
        store.setFocusedDetailPane(pane);
        final save = controller.saveMachine(profile);
        var saved = false;
        unawaited(save.then((_) => saved = true));
        await waitFor(() => saved);
        expect(store.stateFor(profile.id)?.snapshot, isNull);
        final closed = store.focusedDetailPaneKey;
        expect(closed?.isTombstone, isTrue);
        expect(store.closedPaneTombstones[closed]?.displayName, 'claude-1');
        return profile;
      }

      await connect(
        remembered,
        secret: password,
        label: 'CONNECT',
        firstUse: true,
        rememberPassword: true,
      );
      expect(
        (await tester.runAsync(() => credentials.getPassword(remembered.id)))
            ?.password,
        password,
      );

      await connect(sessionOnly, secret: password, label: 'CONNECT');
      expect(
        (await tester.runAsync(() => credentials.getPassword(sessionOnly.id)))
            ?.password,
        isNull,
      );
      expect(
        pool.sessionCredentialCache.machinePassword(sessionOnly.id),
        password,
      );
      final renamed = await editEndpoint(
        sessionOnly.copyWith(username: 'different-user'),
      );
      await connect(renamed, secret: password, label: 'CONNECT', start: false);
      expect(ssh.usernamesReceived, contains('different-user'));

      await connect(publicKey, secret: passphrase, label: 'UNLOCK & CONNECT');
      expect(ssh.verifiedPublicKeySignatures, 1);
      expect(
        pool.sessionCredentialCache.keyPassphrase(publicKey.keyId!),
        passphrase,
      );
      ssh.authorizedKey = replacementPair.toPublicKey();
      final newKey = await editEndpoint(
        publicKey.copyWith(keyId: () => replacement.id),
      );
      await connect(
        newKey,
        secret: passphrase,
        label: 'UNLOCK & CONNECT',
        start: false,
      );
      expect(ssh.verifiedPublicKeySignatures, 2);
      expect(
        (await tester.runAsync(() => keys.getSecretRecord(replacement.id)))
            ?.storedPassphrase,
        isNull,
      );

      const savedName = 'Saved from form';
      const savedUsername = 'cold-start-user';
      unawaited(
        Navigator.of(tester.element(find.byType(FeedShellScreen)))
            .pushNamed('/machines/new'),
      );
      await tester.pumpAndSettle();

      Future<void> tapForm(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Future<void> enterForm(String label, String value) async {
        final input = find.descendant(
          of: find.widgetWithText(HerdrTextField, label),
          matching: find.byType(EditableText),
        );
        await tester.ensureVisible(input);
        await tester.enterText(input, value);
        await tester.pumpAndSettle();
      }

      await tapForm('PASSWORD');
      await enterForm('Display Name', savedName);
      await enterForm('Host / IP', '127.0.0.1');
      await enterForm('Port', '${ssh.port}');
      await enterForm('SSH Username', savedUsername);
      await enterForm('SSH Password', password);
      expect(
        tester
            .widget<HerdrSwitch>(
              find.widgetWithText(
                HerdrSwitch,
                'Remember password in Keychain/Keystore',
              ),
            )
            .value,
        isTrue,
      );
      await tapForm('ADVANCED');
      await enterForm('Custom Socket Path (optional override)', socketPath);
      await tapForm('SAVE & CONNECT');
      await waitFor(() => find.byType(MachineFormScreen).evaluate().isEmpty);
      final saved = (await tester.runAsync(hosts.load))!.machines
          .singleWhere((machine) => machine.name == savedName);
      expect(saved.rememberPassword, isTrue);
      expect(saved.autoConnect, isTrue);
      expect(saved.port, ssh.port);
      expect(
        (await tester.runAsync(() => credentials.getPassword(saved.id)))
            ?.password,
        password,
      );
      await waitFor(
        () => store.stateFor(saved.id)?.syncPhase == SessionSyncPhase.live,
      );
      expect(ssh.usernamesReceived, contains(savedUsername));
      final previousPasswordAttempts = ssh.authMethodsReceived
          .where((method) => method == 'password')
          .length;
      expect(previousPasswordAttempts, greaterThan(0));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(pool.dispose);
      final coldPool = (await tester.runAsync(() async => createPool()))!;
      addTearDown(coldPool.dispose);
      expect(coldPool.sessionCredentialCache.isNotEmpty, isFalse);
      await tester.pumpWidget(
        MyApp(
          machineRepository: hosts,
          knownHostRepository: pins,
          transportPool: coldPool,
        ),
      );
      await waitFor(() {
        final current = find.byType(FeedShellScreen);
        if (current.evaluate().isEmpty) return false;
        return tester
                .widget<FeedShellScreen>(current)
                .sessionStore
                .stateFor(saved.id)
                ?.syncPhase ==
            SessionSyncPhase.live;
      });
      expect(
        ModalRoute.of(tester.element(find.byType(FeedShellScreen)))
            ?.settings
            .name,
        '/feed',
      );
      expect(find.text('SSH PASSWORD REQUIRED'), findsNothing);
      expect(find.text('claude-1'), findsOneWidget);
      expect(
        ssh.authMethodsReceived.where((method) => method == 'password'),
        hasLength(previousPasswordAttempts + 1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final brightness in Brightness.values) {
    final themeLabel = brightness.name;

    group('FeedShellScreen ($themeLabel theme)', () {
      for (final viewport in const [
        Size(390, 780),
        Size(768, 1024),
        Size(844, 390),
      ]) {
        testWidgets('credential precedence in feed and switcher at $viewport', (
          tester,
        ) async {
          await _setViewport(tester, viewport);
          final passwordHost = _m2.copyWith(
            authMode: AuthMode.password,
            rememberPassword: false,
          );
          final harness = _FeedTestHarness(machines: [_m1, passwordHost]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(passwordHost.id, _sampleM2Snapshot());

          PaneKey? opened;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenAgent: (pane) => opened = pane,
              ),
            ),
          );
          await tester.pumpAndSettle();

          Future<void> challenge(int requestId) async {
            final credential = CredentialChallenge(
              correlationId: passwordHost.id,
              handshakeId: 7,
              requestId: requestId,
              kind: CredentialKind.password,
              allowRemember: false,
            );
            harness.gateway.emitState(
              MachineTransportState(
                machineId: passwordHost.id,
                phase: ConnectionPhase.awaitingCredential,
                connectionGeneration: 1,
                credentialChallenge: credential,
              ),
            );
            harness.gateway.emit(credential);
            await tester.pumpAndSettle();
          }

          Future<void> tapVisible(Finder finder) async {
            await tester.ensureVisible(finder);
            await tester.tap(finder);
            await tester.pumpAndSettle();
          }

          await challenge(1);
          expect(find.text('SSH PASSWORD REQUIRED'), findsNothing);
          expect(find.text('UNLOCK'), findsOneWidget);
          await tapVisible(find.text('claude-1').first);
          expect(
            opened ?? harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'pane-1'),
          );
          if (harness.sessionStore.focusedDetailPaneKey != null) {
            harness.sessionStore.setFocusedDetailPane(null);
            await tester.pumpAndSettle();
          }
          await tapVisible(find.text('UNLOCK'));
          expect(find.text('SSH PASSWORD REQUIRED'), findsOneWidget);
          await tapVisible(find.text('CANCEL'));

          harness.sessionStore.setHostScope(passwordHost.id);
          await challenge(2);
          expect(
            find.text('SSH CREDENTIALS REQUIRED · ${passwordHost.name}'),
            findsOneWidget,
          );
          expect(find.textContaining('OFFLINE — STALE SNAPSHOT'), findsNothing);
          expect(
            harness.sessionStore.stateFor(passwordHost.id)?.snapshot,
            isNotNull,
          );
          await tapVisible(find.text('UNLOCK'));
          expect(find.text('SSH PASSWORD REQUIRED'), findsOneWidget);
          await tapVisible(find.text('CANCEL'));

          harness.sessionStore.setHostScope(null);
          await challenge(3);
          await tapVisible(find.byType(HerdrPopoverButton).first);
          final sheet = find.byType(HerdrTopSheet);
          expect(sheet, findsOneWidget);
          await tapVisible(
            find.descendant(of: sheet, matching: find.text(passwordHost.name)),
          );
          expect(find.byType(HerdrTopSheet, skipOffstage: false), findsNothing);
          expect(find.text('SSH PASSWORD REQUIRED'), findsOneWidget);
          expect(harness.sessionStore.activeHostScope, isNull);
        });

        for (final authMode in [AuthMode.privateKey, AuthMode.password]) {
          testWidgets(
            'feed retries respect ${authMode.name} storage at $viewport',
            (tester) async {
              await _setViewport(tester, viewport);
              final isKey = authMode == AuthMode.privateKey;
              final host = _m2.copyWith(
                authMode: authMode,
                keyId: isKey ? () => MachineProfile.generateUuidV4() : null,
                rememberPassword: !isKey,
              );
              final harness = _FeedTestHarness(machines: [_m1, host]);
              addTearDown(harness.dispose);
              await harness.initialize();
              await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
              final controller = harness.machineController;
              final storageKey = isKey ? keysStorageKey : credentialsStorageKey;
              final error = HerdrTransportError(
                kind: isKey
                    ? HerdrTransportErrorKind.keyDecryptFailed
                    : HerdrTransportErrorKind.authDenied,
                message: 'SSH credential rejected.',
                isRetryable: false,
              );

              void showError({int generation = 0}) {
                harness.gateway.emitState(
                  MachineTransportState(
                    machineId: host.id,
                    phase: ConnectionPhase.error,
                    connectionGeneration: generation,
                    error: error,
                    keyDecryptIsWrongStoredPassphrase: isKey,
                  ),
                );
              }

              Future<void> tapVisible(Finder finder) async {
                await tester.ensureVisible(finder);
                await tester.tap(finder);
                await tester.pumpAndSettle();
              }

              Future<void> changeStore({required bool blocked}) async {
                if (blocked) {
                  harness.kvStore.setRawValue(storageKey, '{');
                } else {
                  await harness.kvStore.delete(storageKey);
                }
                await controller.reloadStores(connectAuto: false);
                await tester.pumpAndSettle();
                expect(controller.isConnectionBlocked(host), blocked);
              }

              final retries = harness.gateway.sentCommands
                  .whereType<RetryMachine>();
              void expectRetry(int count) {
                expect(retries, hasLength(count));
                expect(retries.last.machineId, host.id);
                expect(retries.last.bypassStoredPassphrase, isKey);
              }

              showError();
              var openedHostsCount = 0;
              await tester.pumpWidget(
                _buildThemedApp(
                  brightness: brightness,
                  home: FeedShellScreen(
                    sessionStore: harness.sessionStore,
                    machineController: controller,
                    onOpenHosts: () => openedHostsCount++,
                  ),
                ),
              );
              await tester.pumpAndSettle();
              final inline = find.widgetWithText(HerdrInlineCliButton, 'RETRY');
              await changeStore(blocked: true);
              expect(
                tester.widget<HerdrInlineCliButton>(inline).onPressed,
                isNull,
              );
              expect(find.text('claude-1'), findsWidgets);

              await tapVisible(find.byType(HerdrPopoverButton).first);
              final switcher = find.byType(HerdrTopSheet);
              expect(
                find.descendant(of: switcher, matching: find.text('BLOCKED')),
                findsOneWidget,
              );
              expect(retries, isEmpty);
              await tapVisible(
                find.descendant(of: switcher, matching: find.text(host.name)),
              );
              expect(openedHostsCount, 1);
              expect(find.byType(HerdrTopSheet), findsNothing);
              await changeStore(blocked: false);
              await tapVisible(inline);
              expectRetry(1);

              showError();
              await tester.pumpAndSettle();
              await tapVisible(inline);
              expectRetry(2);

              await harness.syncMachineLive(host.id, _sampleM2Snapshot());
              harness.sessionStore.setHostScope(host.id);
              showError(generation: 1);
              await tester.pumpAndSettle();
              expect(
                find.textContaining('OFFLINE — STALE SNAPSHOT'),
                findsOneWidget,
              );
              final stale = find.widgetWithText(HerdrInlineCliButton, 'RETRY');
              await changeStore(blocked: true);
              expect(
                tester.widget<HerdrInlineCliButton>(stale).onPressed,
                isNull,
              );
              // Verify blocked precedence in NAV-HOST-SWITCHER across stale, security-challenge, and disconnected phases.
              await tapVisible(find.byType(HerdrPopoverButton).first);
              await tapVisible(
                find.descendant(of: switcher, matching: find.text(host.name)),
              );
              expect(openedHostsCount, 2);

              harness.emitTransportPhase(
                host.id,
                ConnectionPhase.awaitingHostKey,
                hostKeyChallenge: HostKeyChallenge(
                  correlationId: host.id,
                  handshakeId: 77,
                  hostPortKey: host.hostPortKey,
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp1,
                  isMismatch: false,
                ),
              );
              await tester.pumpAndSettle();
              await tapVisible(find.byType(HerdrPopoverButton).first);
              expect(
                find.descendant(of: switcher, matching: find.text('BLOCKED')),
                findsOneWidget,
              );
              await tapVisible(
                find.descendant(of: switcher, matching: find.text(host.name)),
              );
              expect(openedHostsCount, 3);

              harness.emitTransportPhase(host.id, ConnectionPhase.disconnected);
              await tester.pumpAndSettle();
              await tapVisible(find.byType(HerdrPopoverButton).first);
              expect(
                find.descendant(of: switcher, matching: find.text('BLOCKED')),
                findsOneWidget,
              );
              await tapVisible(
                find.descendant(of: switcher, matching: find.text(host.name)),
              );
              expect(openedHostsCount, 4);

              showError(generation: 1);
              await tester.pumpAndSettle();
              expectRetry(2);
              await changeStore(blocked: false);
              await tapVisible(stale);
              expectRetry(3);
            },
          );
        }
      }

      testWidgets(
        'Portrait 390x780 FEED-BY-WS: unclipped topbar, no HOSTS button, desktop order, 50dp rows, Semantics, zero duplicate chips/focus controls, onOpenAgent',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          PaneKey? openedAgent;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenAgent: (k) => openedAgent = k,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Topbar: HerdrPopoverButton (`all/`) and !2 unclipped at 390px, HOSTS hidden <600dp.
          final hostTrigger = find.byType(HerdrPopoverButton).first;
          final triageTrigger = find.text('!2');
          expect(hostTrigger, findsOneWidget);
          expect(
            find.descendant(of: hostTrigger, matching: find.text('ALL HOSTS')),
            findsOneWidget,
          );
          expect(triageTrigger, findsOneWidget);
          expect(find.text('HOSTS'), findsNothing);
          expect(find.text('AGENTS (5)'), findsWidgets);
          expect(find.text('SHELLS (1)'), findsOneWidget);

          final topBarRect = tester.getRect(find.byType(HerdrTopBar));
          expect(topBarRect.height, 40);
          expect(tester.getRect(hostTrigger).left, greaterThanOrEqualTo(0));
          expect(tester.getRect(triageTrigger).right, lessThanOrEqualTo(390));

          // Desktop workspace -> agent ordering (NOT urgency sorted; Shells excluded from Agents view).
          final rowFinder = find.byType(HerdrAgentRow);
          expect(rowFinder, findsNWidgets(5));
          for (var i = 0; i < 5; i++) {
            expect(tester.getSize(rowFinder.at(i)).height, 48);
          }

          final names = <String>[
            'claude-1',
            'codex-review',
            'test-watcher',
            'claude-ui',
            'codex-deploy',
          ];
          for (var i = 0; i < names.length - 1; i++) {
            final topA = tester.getRect(find.text(names[i])).top;
            final topB = tester.getRect(find.text(names[i + 1])).top;
            expect(topA, lessThan(topB));
          }
          expect(find.text('zsh'), findsNothing);
          expect(find.byType(HerdrAgentIcon), findsNWidgets(5));

          // Zero duplicate status chips or desktop-focus controls.
          expect(find.text('BLK'), findsNothing);
          expect(find.text('RUN'), findsNothing);
          expect(find.text('OK'), findsNothing);
          expect(find.text('IDL'), findsNothing);
          expect(find.text('DESK'), findsNothing);
          expect(find.text('FOCUS'), findsNothing);
          expect(find.text('FOCUS WS'), findsNothing);
          expect(find.text('FOCUS DESK'), findsNothing);

          // Semantics status labels present.
          final semHandle = tester.ensureSemantics();
          expect(
            tester.getSemantics(
              find.bySemanticsLabel(RegExp('claude-1, .*blocked')),
            ),
            isNotNull,
          );
          expect(
            tester.getSemantics(
              find.bySemanticsLabel(
                RegExp('Workspace #1 api, mbp-m3, blocked'),
              ),
            ),
            isNotNull,
          );
          expect(
            tester.getSemantics(
              find.bySemanticsLabel('Blocked triage, 2 blocked'),
            ),
            isNotNull,
          );
          semHandle.dispose();

          // Switch to SHELLS (1) -> hides empty workspaces & shows zsh with zero agent icons.
          await tester.tap(find.text('SHELLS (1)'));
          await tester.pumpAndSettle();
          expect(find.text('zsh'), findsOneWidget);
          expect(find.text('claude-1'), findsNothing);
          expect(find.byType(HerdrAgentIcon), findsNothing);
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrEntitySwitchBar),
              matching: find.text('AGENTS (5)'),
            ),
          );
          await tester.pumpAndSettle();

          // Tapping agent row invokes onOpenAgent.
          await tester.tap(find.text('claude-1'));
          await tester.pumpAndSettle();
          expect(openedAgent, PaneKey(_m1.id, 'pane-1'));
        },
      );

      testWidgets(
        'Portrait-Tablet 768x1024 renders single-column feed with HOSTS pinned in 38dp topbar',
        (tester) async {
          await _setViewport(tester, const Size(768, 1024));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());

          var hostsTapped = false;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () => hostsTapped = true,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.getSize(find.byType(HerdrTopBar)).height, 40);
          expect(find.text('HOSTS'), findsNothing);
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          await tester.tap(find.text('MANAGE HOSTS'));
          await tester.pumpAndSettle();
          expect(hostsTapped, isTrue);
        },
      );

      testWidgets(
        'FEED-SCOPED-HOST & FEED-SCOPED-WS: scoped host bar only when >1 host, workspace filter strip, rev:<n>, and WS-DETAIL 844x390 scroll safety',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          PaneKey? openedFromSheet;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                initialHostScope: _m1.id,
                onOpenAgent: (k) => openedFromSheet = k,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // FEED-SCOPED-HOST shows [mbp-m3/] directly in HerdrTopBar and no HOST SCOPE bar.
          expect(find.text('mbp-m3'), findsOneWidget);
          expect(find.textContaining('HOST SCOPE:'), findsNothing);
          expect(find.text('codex-deploy'), findsNothing);
          expect(find.text('AGENTS (4)'), findsWidgets);
          expect(find.text('SHELLS (1)'), findsOneWidget);

          // Tap workspace tab 1:api -> FEED-SCOPED-WS.
          await _scopeWsViaUi(tester, '1:api');
          await tester.pumpAndSettle();

          expect(find.text('ALL (3)'), findsOneWidget);
          expect(find.text('BLK (1)'), findsOneWidget);
          expect(find.text('RUN (1)'), findsOneWidget);
          expect(find.text('OK (1)'), findsOneWidget);
          expect(
            find.textContaining('herdr-api · linked worktree'),
            findsOneWidget,
          );
          expect(find.textContaining('rev:418'), findsOneWidget);

          // Filter by BLK (1); HerdrEntitySwitchBar counts stay scoped to (ws-1) ignoring status filter.
          await tester.tap(find.text('BLK (1)'));
          await tester.pumpAndSettle();
          expect(find.text('claude-1'), findsOneWidget);
          expect(find.text('codex-review'), findsNothing);
          expect(find.text('test-watcher'), findsNothing);
          expect(find.text('AGENTS (3)'), findsWidgets);
          expect(find.text('SHELLS (0)'), findsOneWidget);

          // Reset filter via ALL (3).
          await tester.tap(find.text('ALL (3)'));
          await tester.pumpAndSettle();
          expect(find.text('codex-review'), findsOneWidget);

          // Open WS-DETAIL via clickable HerdrTelemetryBar.
          expect(byHerdrIcon(HerdrIconName.moreVert), findsNothing);
          await tester.tap(
            find.bySemanticsLabel('Workspace details for #1 api'),
          );
          await tester.pumpAndSettle();

          expect(find.text('WORKSPACE #1 API │ MBP-M3'), findsOneWidget);
          expect(find.text('Repo'), findsOneWidget);
          expect(find.text('herdr-api (Linked worktree)'), findsOneWidget);
          expect(find.text('Checkout'), findsOneWidget);
          expect(find.text('~/dev/herdr-api-nav'), findsOneWidget);
          expect(find.text('Session'), findsOneWidget);
          expect(find.text('default · 3 agents · 0 shells'), findsOneWidget);
          expect(find.text('AGENTS IN #1 API (3)'), findsOneWidget);
          // WORKSPACE ACTIONS are gone; SCOPE WORKSPACE is hidden once scoped.
          expect(find.text('FUTURE SPEC'), findsNothing);
          expect(find.text('+ NEW AGENT'), findsNothing);
          expect(find.text('SCOPE WORKSPACE'), findsNothing);

          // Tap agent inside WS-DETAIL -> opens agent directly.
          await tester.tap(find.text('codex-review').last);
          await tester.pumpAndSettle();
          expect(openedFromSheet, PaneKey(_m1.id, 'pane-2'));

          // Landscape 844x390 WS-DETAIL scroll safety (zero overflow) & active scroll.
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsLabel('Workspace details for #1 api'),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('WORKSPACE #1 API │ MBP-M3'), findsOneWidget);
          expect(find.text('CLOSE WS'), findsNothing);
        },
      );

      testWidgets('Single-host scope hides HOST SCOPE telemetry bar', (
        tester,
      ) async {
        await _setViewport(tester, const Size(390, 780));
        final harness = _FeedTestHarness(machines: [_m1]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());

        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(HerdrPopoverButton).first,
            matching: find.text('mbp-m3'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('HOST SCOPE:'), findsNothing);
      });

      testWidgets(
        'NAV-HOST-SWITCHER: security phase precedence over stale, modal return-in-place, and V2 PluginExtensionRegistry visibility',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          String? openedPluginMachine;
          final pluginExt = _TestPluginExtension(
            pluginId: 'herdr-greenlight',
            displayName: 'herdr-greenlight',
            badgeLabel: 'PR',
            onOpenCallback: (mId, _) => openedPluginMachine = mId,
          );
          final registry = PluginExtensionRegistry([pluginExt]);

          final harness = _FeedTestHarness(
            machines: [_m1, _m3],
            pins: [
              KnownHostPin(
                hostPortKey: _m3.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                version: 1,
                trustedAt: DateTime.utc(2026, 11, 20),
              ),
            ],
            pluginsByMachine: {
              _m1.id: [
                InstalledPluginInfo(
                  pluginId: 'herdr-greenlight',
                  name: 'Greenlight',
                  version: '0.2.0',
                  manifestPath: '/tmp/plugin.toml',
                  pluginRoot: '/tmp',
                  enabled: true,
                ),
              ],
            },
          );
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m3.id, _sampleM3StaleSnapshot());

          // Previously synced m3 disconnects and hits hostKeyMismatch!
          harness.emitTransportPhase(
            _m3.id,
            ConnectionPhase.error,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.hostKeyMismatch,
              message: 'Host key mismatch',
              isRetryable: false,
            ),
            mismatchDetails: HostKeyMismatchDetails(
              hostPortKey: _m3.hostPortKey,
              previousKeyType: 'ssh-ed25519',
              previousFingerprintSha256: _fp1,
              previousTrustedAt: DateTime.utc(2026, 11, 20),
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp2,
              expectedPinVersion: 1,
            ),
          );
          await tester.pump();

          // First render with empty registry -> V2 PLUGINS omitted.
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          expect(find.text('V2 PLUGINS'), findsNothing);
          // m3 shows KEY chip (security precedence over STALE!), zero inline buttons.
          final sheetScope = find.byType(HerdrTopSheet);
          expect(sheetScope, findsOneWidget);
          expect(
            find.descendant(
              of: sheetScope,
              matching: find.byType(HerdrInlineCliButton),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: sheetScope,
              matching: find.widgetWithText(HerdrChip, 'KEY'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sheetScope, matching: find.text('STALE')),
            findsNothing,
          );
          await tester.tap(_sheetClose());
          await tester.pumpAndSettle();

          // Re-render with populated PluginExtensionRegistry -> V2 PLUGINS visible.
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                pluginRegistry: registry,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          expect(find.text('V2 PLUGINS'), findsOneWidget);
          expect(find.text('herdr-greenlight'), findsOneWidget);
          await tester.tap(find.text('herdr-greenlight'));
          await tester.pumpAndSettle();
          expect(openedPluginMachine, _m1.id);

          // Tap m3 row in NAV-HOST-SWITCHER -> sheet pops first, security modal opens, and cancels back to /feed in-place!
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text(_m3.name),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Remote Host Key Changed!'), findsOneWidget);
          await tester.tap(find.text('Cancel (Keep Existing Pin)'));
          await tester.pumpAndSettle();
          expect(find.text('Remote Host Key Changed!'), findsNothing);
          expect(find.byType(HerdrPopoverButton).first, findsOneWidget);
        },
      );

      testWidgets(
        'Recovery states: FEED-SYNCING, FEED-STALE (with hostKeyMismatch precedence), online syncError, FEED-SYNC-ERR, mixed ALL HOSTS, NAV-HOME-EMPTY, and mid-session known_hosts block',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(
            machines: [_m1, _m2],
            pins: [
              KnownHostPin(
                hostPortKey: _m1.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                version: 1,
                trustedAt: DateTime.utc(2026, 11, 20),
              ),
            ],
          );
          addTearDown(harness.dispose);
          await harness.initialize();

          var hostsOpened = false;
          MachineProfile? diagMachine;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () => hostsOpened = true,
                onOpenDiagnostics: (m) => diagMachine = m,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // 1. Mixed ALL HOSTS: m1 live + m2 disconnected -> inline CONNECT + DIAG for m2.
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await tester.pumpAndSettle();
          expect(find.text('linux-dev'), findsOneWidget);
          expect(find.text('CONNECT'), findsOneWidget);

          // 2. m2 syncs and fails (snapshot == null, syncError) -> inline SYNC ERR + RESYNC.
          harness.nextSnapshots.remove(_m2.id);
          harness.emitConnectedSyncing(_m2.id);
          await tester.pumpAndSettle();
          expect(find.text('SYNC ERR'), findsOneWidget);
          expect(find.text('RESYNC'), findsOneWidget);

          // 3. m1 becomes empty live, m2 still syncError -> NAV-HOME-EMPTY MUST NOT show while non-live host row exists.
          await harness.syncMachineLive(_m1.id, _emptySnapshot());
          await tester.pumpAndSettle();
          expect(find.text('No open workspaces on active hosts'), findsNothing);

          // 4. m2 syncs empty live -> now NAV-HOME-EMPTY renders!
          await harness.syncMachineLive(_m2.id, _emptySnapshot());
          await tester.pumpAndSettle();
          expect(find.text('LIVE'), findsOneWidget);
          expect(find.text('0 WS'), findsOneWidget);
          expect(
            find.text('No open workspaces on active hosts'),
            findsOneWidget,
          );
          expect(find.text('RESYNC'), findsOneWidget);
          expect(find.text('HOSTS'), findsOneWidget);

          // 5. Scope to m1 with snapshot, then syncing -> FEED-SYNCING retains prior snapshot + !N + DIAG.
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          harness.sessionStore.setHostScope(_m1.id);
          harness.holdSnapshotMachines.add(_m1.id);
          harness.emitConnectedSyncing(_m1.id);
          await tester.pump();
          expect(find.text('SYNCING LIVE SESSION · mbp-m3…'), findsOneWidget);
          expect(find.textContaining('!'), findsWidgets);
          expect(find.text('claude-1'), findsOneWidget);
          await tester.tap(find.text('DETAILS').first);
          await tester.pumpAndSettle();
          expect(diagMachine?.id, _m1.id);
          harness.holdSnapshotMachines.remove(_m1.id);

          // 6. Complete sync then hit online syncError with cached snapshot -> online syncError banner over cached rows.
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          harness.nextSnapshots.remove(_m1.id);
          harness.emitConnectedSyncing(_m1.id);
          await tester.pumpAndSettle();
          expect(find.text('SESSION SYNC FAILED · mbp-m3'), findsOneWidget);
          expect(find.text('RESYNC'), findsOneWidget);
          expect(find.text('claude-1'), findsOneWidget);

          // 7. Reconnect -> reconnecting -> FEED-STALE.
          harness.emitTransportPhase(
            _m1.id,
            ConnectionPhase.reconnecting,
            attempt: 3,
            nextRetryAt: DateTime.utc(2026, 11, 24, 14, 22, 4),
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.networkError,
              message: 'Network unreachable',
              isRetryable: true,
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.textContaining('OFFLINE — STALE SNAPSHOT'),
            findsOneWidget,
          );
          expect(find.text('RETRY'), findsOneWidget);

          // 8. Reconnecting host enters hostKeyMismatch -> security precedence replaces RETRY NOW with REVIEW KEY CHANGE!
          harness.emitTransportPhase(
            _m1.id,
            ConnectionPhase.error,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.hostKeyMismatch,
              message: 'Host key mismatch',
              isRetryable: false,
            ),
            mismatchDetails: HostKeyMismatchDetails(
              hostPortKey: _m1.hostPortKey,
              previousKeyType: 'ssh-ed25519',
              previousFingerprintSha256: _fp1,
              previousTrustedAt: DateTime.utc(2026, 11, 20),
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp2,
              expectedPinVersion: 1,
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('REVIEW KEY CHANGE'), findsOneWidget);

          // 9. Mid-session known_hosts block -> danger banner with OPEN HOSTS.
          await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
          await harness.machineController.refreshKnownHostsOnly();
          await tester.pumpAndSettle();
          expect(find.text('KNOWN HOSTS STORAGE BLOCKED'), findsOneWidget);
          expect(find.text('OPEN HOSTS'), findsOneWidget);
          await tester.tap(find.text('OPEN HOSTS'));
          await tester.pumpAndSettle();
          expect(hostsOpened, isTrue);
        },
      );

      testWidgets(
        'NAV-TRIAGE: NEEDS ATTENTION JUMP clears conflicting scopes + OFFLINE / STALE VIEW opens FEED-STALE',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(machines: [_m1, _m2, _m3]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
          await harness.syncMachineLive(_m3.id, _sampleM3StaleSnapshot());
          harness.emitTransportPhase(_m3.id, ConnectionPhase.disconnected);
          await Future<void>.microtask(() {});
          await Future<void>.microtask(() {});
          await Future<void>.microtask(() {});

          PaneKey? jumpedTo;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                initialHostScope: _m1.id,
                onOpenAgent: (k) => jumpedTo = k,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Scope to ws-1 on m1; liveBlockedCount is still 2 cross-host.
          harness.sessionStore.setScopedWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('!2'));
          await tester.pumpAndSettle();

          expect(find.textContaining('ATTENTION TRIAGE'), findsOneWidget);
          expect(find.text('NEEDS ATTENTION (2)'), findsOneWidget);
          expect(find.text('OFFLINE / STALE (1)'), findsOneWidget);
          expect(find.text('JUMP'), findsNothing);
          expect(find.text('VIEW'), findsNothing);

          // Tap codex-deploy row on m2 directly -> clears conflicting scope on m1.
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text('codex-deploy'),
            ),
          );
          await tester.pumpAndSettle();
          expect(jumpedTo, PaneKey(_m2.id, 'pane-m2-1'));
          expect(harness.sessionStore.activeHostScope, isNull);
          expect(harness.sessionStore.scopedWorkspaceKey, isNull);

          // Re-open triage and tap stale build-rig row directly -> scopes to m3 FEED-STALE.
          await tester.tap(find.text('!2'));
          await tester.pumpAndSettle();
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.text('build-rig'),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(harness.sessionStore.activeHostScope, _m3.id);
          expect(
            find.textContaining('OFFLINE — STALE SNAPSHOT'),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'Landscape 844x390 LAND-FEED-SPLIT & LAND-TERM-FULL: 250dp rail, 32dp aligned headers delta==0, 44dp rows, HOSTS pinned, full-width toggle & slot hooks',
        (tester) async {
          await _setViewport(tester, const Size(844, 390));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                paneSlotBuilder: (ctx, args) =>
                    Center(child: Text('CUSTOM_SLOT:${args.pane.paneId}')),
                paneHeaderActionsBuilder: (ctx, args) => [
                  HerdrInlineCliButton(
                    label: 'INFO',
                    minHeight: 22,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.getSize(find.byType(HerdrTopBar)).height, 32);
          expect(find.text('HOSTS'), findsNothing);

          // 32dp entity switch bar & 32dp stage header aligned with delta === 0, plus 32dp workspace header.
          final switchBar = find.byType(HerdrEntitySwitchBar).first;
          final wsHdr = find.byType(HerdrWorkspaceHeader).first;
          final stageHdr = find.byType(FeedStageHeader).first;
          expect(tester.getSize(switchBar).height, 32);
          expect(tester.getSize(wsHdr).height, 32);
          expect(tester.getSize(stageHdr).height, 32);
          expect(
            tester.getRect(switchBar).top,
            equals(tester.getRect(stageHdr).top),
          );
          expect(
            tester
                .getSize(find.byKey(const ValueKey<String>('feed_rail')))
                .width,
            250,
          );
          expect(tester.getSize(find.byType(HerdrAgentRow).first).height, 44);
          expect(find.text('CUSTOM_SLOT:pane-1'), findsOneWidget);

          // Toggle full-width LAND-TERM-FULL via ⤢.
          await tester.tap(find.bySemanticsLabel('Expand terminal full width'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.text('HOSTS'), findsNothing);
          expect(find.text('INFO'), findsOneWidget);
          expect(find.byType(HerdrWorkspaceHeader), findsNothing);
          expect(find.text('CUSTOM_SLOT:pane-1'), findsOneWidget);

          // Restore split rail via ‹ RAIL.
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrWorkspaceHeader), findsWidgets);
        },
      );

      testWidgets(
        'Tablet 1024x768 TAB-MASTER-DETAIL & TAB-DUAL-TERM: 340dp rail, 44dp delta==0, !N TRIAGE, conditional peek bar, SPLIT 2 disabled <2 agents, STREAMS X/2, SWAP RIGHT PANE',
        (tester) async {
          await _setViewport(tester, const Size(1024, 768));
          final harness = _FeedTestHarness(machines: [_m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          // Single-agent snapshot first -> SPLIT 2 must be HerdrDisabledButton!
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.getSize(find.byType(HerdrTopBar)).height, 40);
          expect(find.text('!1'), findsOneWidget);
          expect(find.text('HOSTS'), findsNothing);
          expect(find.byType(HerdrDisabledButton), findsOneWidget);
          // Only 1 blocked agent -> no other blocked agent -> peek bar hidden.
          expect(find.byType(HerdrPeekBar), findsNothing);

          // Now load multi-agent m1 snapshot alongside m2.
          await harness.machineRepo.save(_m1);
          await harness.machineController.reloadStores();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await tester.pumpAndSettle();

          // Verify 340dp rail, 40dp entity switch bar & stage headers delta === 0, 36dp workspace header, and peek bar visible.
          final switchBar = find.byType(HerdrEntitySwitchBar).first;
          final wsHdr = find.byType(HerdrWorkspaceHeader).first;
          final stageHdr = find.byType(FeedStageHeader).first;
          expect(tester.getSize(switchBar).height, 40);
          expect(tester.getSize(wsHdr).height, 36);
          expect(tester.getSize(stageHdr).height, 40);
          expect(
            tester.getRect(switchBar).top,
            equals(tester.getRect(stageHdr).top),
          );
          expect(
            tester
                .getSize(find.byKey(const ValueKey<String>('feed_rail')))
                .width,
            340,
          );
          expect(find.byType(HerdrPeekBar), findsOneWidget);

          // Tapping peek bar switches focusedDetailPaneKey in-place to next blocked agent.
          await tester.tap(find.byType(HerdrPeekBar));
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'pane-1'),
          );

          // Enter TAB-DUAL-TERM via SPLIT 2.
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();

          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.text('1-PANE'), findsNothing);
          expect(find.text('STREAMS'), findsNothing);
          expect(find.text('HOSTS'), findsNothing);
          expect(find.text('SWAP RIGHT PANE (MAX 2):'), findsOneWidget);

          // Stage headers in TAB-DUAL-TERM are 40dp.
          final dualHeaders = find.byType(FeedStageHeader);
          expect(dualHeaders, findsNWidgets(2));
          expect(tester.getSize(dualHeaders.at(0)).height, 40);
          expect(tester.getSize(dualHeaders.at(1)).height, 40);

          // Swap right pane using .pane-swap-bar (`pane-5` shell `[free]`/`zsh` is cross-entity swapped!).
          await tester.tap(
            find.descendant(
              of: find.byType(FeedDualSwapBar),
              matching: find.text('claude-ui'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m1.id, 'pane-4'),
          );

          // Close right pane via × -> returns to TAB-MASTER-DETAIL keeping left.
          await tester.tap(find.bySemanticsLabel('Close right pane'));
          await tester.pumpAndSettle();
          expect(find.text('SPLIT 2'), findsOneWidget);
          expect(find.byType(HerdrWorkspaceHeader), findsWidgets);
        },
      );

      testWidgets(
        'TAB-DUAL-TERM omits STREAMS chip when streamsIndicatorLabel == null and hides swap bar when <= 2 agents exist',
        (tester) async {
          await _setViewport(tester, const Size(1024, 768));
          final twoAgentSnap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-a',
                number: 1,
                label: 'alpha',
                activeTabId: 'tab-a',
                paneCount: 2,
              ),
            ],
            tabs: [
              _tab(
                id: 'tab-a',
                wsId: 'ws-a',
                number: 1,
                label: '',
                paneCount: 2,
              ),
            ],
            panes: [
              _pane(id: 'p1', wsId: 'ws-a', tabId: 'tab-a', label: 'agent-1'),
              _pane(id: 'p2', wsId: 'ws-a', tabId: 'tab-a', label: 'agent-2'),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p1',
                wsId: 'ws-a',
                tabId: 'tab-a',
                name: 'agent-1',
              ),
              _agent(
                paneId: 'p2',
                wsId: 'ws-a',
                tabId: 'tab-a',
                name: 'agent-2',
              ),
            ],
          );
          final harness = _FeedTestHarness(machines: [_m1]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, twoAgentSnap);

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();

          expect(find.text('STREAMS'), findsNothing);
          expect(find.text('SWAP RIGHT PANE (MAX 2):'), findsNothing);

          // Back leaves TAB-DUAL-TERM; scoping a workspace then clears the right pane.
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          await _scopeWsViaUi(tester, '1:alpha');
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.scopedWorkspaceKey,
            WorkspaceKey(_m1.id, 'ws-a'),
          );
          expect(harness.sessionStore.dualRightPaneKey, isNull);
          expect(find.text('ALL (2)'), findsOneWidget);
        },
      );

      testWidgets(
        'WS-DETAIL without worktree omits Repo/Checkout and FEED-SYNC-ERR renders top danger banner with RESYNC + DIAG',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(machines: [_m3]);
          addTearDown(harness.dispose);
          await harness.initialize();

          // First-sync failure on m3 (snapshot == null, syncError) -> FEED-SYNC-ERR.
          harness.emitConnectedSyncing(_m3.id);
          await Future<void>.microtask(() {});
          await Future<void>.microtask(() {});
          await Future<void>.microtask(() {});
          await Future<void>.microtask(() {});

          MachineProfile? diagTarget;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenDiagnostics: (m) => diagTarget = m,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('SESSION SYNC FAILED · build-rig'), findsOneWidget);
          expect(find.text('DETAILS'), findsOneWidget);
          await tester.tap(find.text('DETAILS'));
          await tester.pumpAndSettle();
          expect(diagTarget?.id, _m3.id);

          // Now sync m3 live with worktree == null, scope into 1:ci-runner, and inspect WS-DETAIL.
          await harness.syncMachineLive(_m3.id, _sampleM3StaleSnapshot());
          await tester.pumpAndSettle();

          await _scopeWsViaUi(tester, '1:ci-runner');
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsLabel(RegExp(r'^Workspace details for')),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('WORKSPACE #1 CI-RUNNER │ BUILD-RIG'),
            findsOneWidget,
          );
          expect(find.text('Repo'), findsNothing);
          expect(find.text('Checkout'), findsNothing);
          expect(find.text('Session'), findsOneWidget);
          expect(find.text('default · 1 agent · 0 shells'), findsOneWidget);
        },
      );

      testWidgets(
        'TAB-DUAL-TERM NAV-TRIAGE JUMP replaces right pane and closed-left tombstone fold promotes right pane',
        (tester) async {
          await _setViewport(tester, const Size(1024, 768));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Verify selected row in TAB-MASTER-DETAIL rail.
          final firstRow = tester.widget<HerdrAgentRow>(
            find.byType(HerdrAgentRow).first,
          );
          expect(firstRow.selected, isTrue);

          // Enter TAB-DUAL-TERM (left = m1 pane-1, right = m1 pane-2).
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();

          // Open NAV-TRIAGE and tap codex-deploy row on m2 directly -> replaces right pane.
          await tester.tap(find.text('!2'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text('codex-deploy'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m2.id, 'pane-m2-1'),
          );

          // Close left pane (pane-1) -> TERM-PANE-CLOSED in left pane; folding promotes right (m2 pane-m2-1) to focusedDetailPaneKey!
          harness.sessionStore.markPaneClosed(PaneKey(_m1.id, 'pane-1'));
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: harness.sessionStore
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: const EventEnvelope(
                event: EventKind.paneClosed,
                data: PaneClosedEvent(paneId: 'pane-1', workspaceId: 'ws-1'),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('PANE CLOSED ON HOST'), findsOneWidget);
          await tester.tap(find.text('DISMISS'));
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m2.id, 'pane-m2-1'),
          );
          expect(harness.sessionStore.dualRightPaneKey, isNull);
        },
      );

      testWidgets(
        'Long 64-char host name at 390x780 clips safely with full semanticLabel and keeps ribbon & triage visible',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          const longName =
              'super-long-production-kubernetes-build-host-name-exceeding-64ch';
          final longHost = _machine(
            id: _m1.id,
            name: longName,
            host: 'long.tail91a.ts.net',
          );
          final harness = _FeedTestHarness(machines: [longHost]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(longHost.id, _sampleM1Snapshot());
          harness.sessionStore.setHostScope(longHost.id);

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('ALL HOSTS'), findsNothing);
          expect(find.text('!1'), findsOneWidget);
          expect(tester.getRect(find.text('!1')).right, lessThanOrEqualTo(390));
          expect(find.bySemanticsLabel('Hosts, $longName'), findsOneWidget);
        },
      );

      testWidgets(
        'KNOWN HOSTS STORAGE BLOCKED banner stays visible in LAND-TERM-FULL and TAB-DUAL-TERM',
        (tester) async {
          await _setViewport(tester, const Size(844, 390));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          var hostsOpened = 0;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () => hostsOpened++,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Enter LAND-TERM-FULL and verify metadata chips + block banner.
          await tester.tap(find.bySemanticsLabel('Expand terminal full width'));
          await tester.pumpAndSettle();
          // The pane title carries status, HOST and WS (all inert); the metadata
          // tokens (`ci:ok`, `pr:#42`) are the body's meta line.
          for (final label in ['HOST', 'WS']) {
            expect(
              find.descendant(
                of: find.byType(HerdrPaneTitle),
                matching: find.text(label),
              ),
              findsOneWidget,
            );
          }
          expect(find.textContaining('pr:#42'), findsOneWidget);
          expect(find.textContaining('ci:ok'), findsOneWidget);

          // Short landscape windows (600x180, 600x250, 600x320) with scoped workspace + tall multiline syncError banner must not overflow or nest vertical scrollables.
          await _setViewport(tester, const Size(600, 180));
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          harness.sessionStore.setHostScope(_m1.id);
          harness.sessionStore.setScopedWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          harness.nextSnapshots.remove(_m1.id);
          final prevOnCommand = harness.gateway.onCommand;
          final twentyLineError = List.generate(
            20,
            (i) => 'Sync diagnostic line ${i + 1}',
          ).join('\n');
          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is FetchSessionSnapshot &&
                cmd.machineId == _m1.id &&
                harness.nextSnapshots[_m1.id] == null) {
              gw.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  transportError: HerdrTransportError(
                    kind: HerdrTransportErrorKind.timeout,
                    message: twentyLineError,
                    isRetryable: false,
                  ),
                ),
              );
              return;
            }
            prevOnCommand?.call(cmd, gw);
          };
          harness.emitConnectedSyncing(_m1.id);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('SESSION SYNC FAILED · mbp-m3'), findsOneWidget);

          // Even at 844x390 with a 20-line syncError banner + scoped workspace, workspace header + filter strip stay pinned while banner & list scroll independently without overflow.
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final railFinder = find.byKey(const ValueKey<String>('feed_rail'));
          final railFeedScrollable = find.descendant(
            of: find.descendant(
              of: railFinder,
              matching: find.byType(CustomScrollView),
            ),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          );
          final enclosingVerticalScrollables = find.ancestor(
            of: railFinder,
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          );
          final headerBtnRectBefore = tester.getRect(
            find.bySemanticsLabel(RegExp(r'^Workspace details for')),
          );
          final bannerRectBefore = tester.getRect(find.text('BLK (1)'));
          final syncBannerScrollable = find.descendant(
            of: find.ancestor(
              of: find.text('SESSION SYNC FAILED · mbp-m3'),
              matching: find.byType(SingleChildScrollView),
            ),
            matching: find.byType(Scrollable),
          );
          final bannerStartOffset = tester
              .state<ScrollableState>(syncBannerScrollable)
              .position
              .pixels;
          final listStartOffset = tester
              .state<ScrollableState>(railFeedScrollable)
              .position
              .pixels;

          await tester.scrollUntilVisible(
            find.text('RESYNC'),
            80,
            scrollable: syncBannerScrollable,
          );
          await tester.pumpAndSettle();
          final bannerAfterOffset = tester
              .state<ScrollableState>(syncBannerScrollable)
              .position
              .pixels;
          expect(bannerAfterOffset, greaterThan(bannerStartOffset));
          expect(
            tester.state<ScrollableState>(railFeedScrollable).position.pixels,
            equals(listStartOffset),
          );
          expect(
            tester.getRect(
              find.bySemanticsLabel(RegExp(r'^Workspace details for')),
            ),
            equals(headerBtnRectBefore),
          );
          expect(
            tester.getRect(find.text('BLK (1)')),
            equals(bannerRectBefore),
          );
          expect(find.text('RESYNC'), findsOneWidget);

          await tester.scrollUntilVisible(
            find.text('test-watcher'),
            80,
            scrollable: railFeedScrollable,
          );
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(railFeedScrollable).position.pixels,
            greaterThan(listStartOffset),
          );
          expect(
            tester.state<ScrollableState>(syncBannerScrollable).position.pixels,
            equals(bannerAfterOffset),
          );
          expect(
            tester.getRect(
              find.bySemanticsLabel(RegExp(r'^Workspace details for')),
            ),
            equals(headerBtnRectBefore),
          );
          expect(
            tester.getRect(find.text('BLK (1)')),
            equals(bannerRectBefore),
          );
          expect(find.text('test-watcher'), findsOneWidget);

          // Reset both scrollables and verify 600x320, 600x250, and 600x142 reach bottom row & recovery actions with zero enclosing scrollables.
          tester.state<ScrollableState>(railFeedScrollable).position.jumpTo(0);
          await _setViewport(tester, const Size(600, 320));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(enclosingVerticalScrollables, findsNothing);
          expect(railFeedScrollable, findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('test-watcher'),
            80,
            scrollable: railFeedScrollable,
          );
          expect(find.text('test-watcher'), findsOneWidget);

          tester.state<ScrollableState>(railFeedScrollable).position.jumpTo(0);
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(600, 250));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(enclosingVerticalScrollables, findsNothing);
          expect(railFeedScrollable, findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('test-watcher'),
            80,
            scrollable: railFeedScrollable,
          );
          await tester.pumpAndSettle();
          expect(find.text('test-watcher'), findsOneWidget);
          final pos250 = tester
              .state<ScrollableState>(railFeedScrollable)
              .position;
          final pinnedOffsetAt250 = pos250.maxScrollExtent * 0.5;
          expect(pinnedOffsetAt250, greaterThan(0));
          expect(pinnedOffsetAt250, lessThan(pos250.maxScrollExtent));
          pos250.jumpTo(pinnedOffsetAt250);
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(railFeedScrollable).position.pixels,
            equals(pinnedOffsetAt250),
          );

          await _setViewport(tester, const Size(600, 142));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(enclosingVerticalScrollables, findsNothing);
          expect(
            find.descendant(
              of: railFinder,
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            ),
            findsOneWidget,
          );
          expect(railFeedScrollable, findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('RESYNC'),
            80,
            scrollable: railFeedScrollable,
          );
          expect(find.text('RESYNC'), findsOneWidget);
          expect(
            find.ancestor(
              of: find.text('RESYNC'),
              matching: find.byType(CustomScrollView),
            ),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(
            find.text('test-watcher'),
            80,
            scrollable: railFeedScrollable,
          );
          await tester.pumpAndSettle();
          expect(find.text('test-watcher'), findsOneWidget);
          expect(
            find.ancestor(
              of: find.text('test-watcher'),
              matching: find.byType(CustomScrollView),
            ),
            findsOneWidget,
          );
          final foldedOffsetAt142 = tester
              .state<ScrollableState>(railFeedScrollable)
              .position
              .pixels;
          expect(foldedOffsetAt142, greaterThan(pinnedOffsetAt250));

          // Returning to 600x250 restores the interior pinned offset (NOT folded offset or maxScrollExtent), and filtering to BLK clamps saved offset to 0.0 cleanly.
          await _setViewport(tester, const Size(600, 250));
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(railFeedScrollable).position.pixels,
            closeTo(pinnedOffsetAt250, 0.01),
          );
          final splitCustomScroll = tester.widget<CustomScrollView>(
            find.descendant(
              of: railFinder,
              matching: find.byType(CustomScrollView),
            ),
          );
          expect(splitCustomScroll.controller, isNull);
          expect(splitCustomScroll.primary, isFalse);
          harness.sessionStore.setAgentStatusFilter(AgentStatusFilter.blocked);
          await tester.pumpAndSettle();
          final blkPos = tester
              .state<ScrollableState>(railFeedScrollable)
              .position;
          final blkClampedOffset = blkPos.pixels;
          expect(blkClampedOffset, equals(blkPos.maxScrollExtent));
          expect(blkClampedOffset, lessThan(pinnedOffsetAt250));
          await _setViewport(tester, const Size(600, 142));
          await tester.pumpAndSettle();
          harness.sessionStore.setAgentStatusFilter(AgentStatusFilter.all);
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(600, 250));
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(railFeedScrollable).position.pixels,
            equals(blkClampedOffset),
          );

          // Restore live m1, return to 844x390, trigger blocked storage -> verify banner across 844x390, 600x250, 600x180, 600x72, and 1024x768.
          harness.gateway.onCommand = prevOnCommand;
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          harness.sessionStore.setHostScope(null);
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          await tester.tap(find.bySemanticsLabel('Expand terminal full width'));
          await tester.pumpAndSettle();

          await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
          await harness.machineController.refreshKnownHostsOnly();
          await tester.pumpAndSettle();
          expect(find.text('KNOWN HOSTS STORAGE BLOCKED'), findsOneWidget);
          await tester.tap(find.text('OPEN HOSTS'));
          await tester.pumpAndSettle();
          expect(hostsOpened, 1);

          // Extreme short landscape windows (600x180, 600x72) and 600x250 blocked-storage checks.
          await _setViewport(tester, const Size(600, 180));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('KNOWN HOSTS STORAGE BLOCKED'), findsOneWidget);
          final blockedBannerScroll = tester.widget<SingleChildScrollView>(
            find.ancestor(
              of: find.text('KNOWN HOSTS STORAGE BLOCKED'),
              matching: find.byType(SingleChildScrollView),
            ),
          );
          expect(blockedBannerScroll.primary, isFalse);

          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(enclosingVerticalScrollables, findsNothing);

          await _setViewport(tester, const Size(600, 142));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(enclosingVerticalScrollables, findsNothing);

          await _setViewport(tester, const Size(600, 72));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(tester.getSize(railFinder).height, equals(40.0));

          await _setViewport(tester, const Size(600, 250));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(enclosingVerticalScrollables, findsNothing);
          expect(railFeedScrollable, findsOneWidget);
          harness.sessionStore.setScopedWorkspace(null);
          await tester.pumpAndSettle();

          // Resize to tablet 1024x768 -> TAB-DUAL-TERM still surfaces banner.
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.text('KNOWN HOSTS STORAGE BLOCKED'), findsOneWidget);
        },
      );

      testWidgets(
        'Route return re-triggers pending security challenge on focused machine and TAB-DUAL-TERM respects scoped workspace + filter',
        (tester) async {
          await _setViewport(tester, const Size(1024, 768));
          final harness = _FeedTestHarness(
            machines: [_m1, _m2],
            pins: [
              KnownHostPin(
                hostPortKey: _m1.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                version: 1,
                trustedAt: DateTime.utc(2026, 11, 20),
              ),
            ],
          );
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          final navKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navKey,
              theme: HerdrTheme.light(),
              darkTheme: HerdrTheme.dark(),
              themeMode: brightness == Brightness.dark
                  ? ThemeMode.dark
                  : ThemeMode.light,
              themeAnimationDuration: Duration.zero,
              scrollBehavior: const HerdrScrollBehavior(),
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Scope to ws-1 (3 agents: 1 blocked, 1 working, 1 done), then filter DONE (<2 matching).
          harness.sessionStore.setScopedWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          harness.sessionStore.setAgentStatusFilter(AgentStatusFilter.done);
          await tester.pumpAndSettle();
          expect(find.byType(HerdrDisabledButton), findsOneWidget);

          // Reset filter to ALL and focus pane-1 -> ws-1 has 3 agents; enter dual mode and verify exact right pane, in-scope swap bar, and ‹ RAIL clear.
          harness.sessionStore.setAgentStatusFilter(AgentStatusFilter.all);
          await tester.pumpAndSettle();
          await tester.tap(find.text('claude-1').first);
          await tester.pumpAndSettle();
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m1.id, 'pane-2'),
          );
          expect(
            find.descendant(
              of: find.byType(FeedDualSwapBar),
              matching: find.text('test-watcher'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byType(FeedDualSwapBar),
              matching: find.text('claude-ui'),
            ),
            findsNothing,
          );
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.dualRightPaneKey, isNull);

          // Under RUN filter, an already-open right pane that completes (working -> done) stays mounted.
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: harness.sessionStore
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'pane-3',
                  workspaceId: 'ws-1',
                  agentStatus: AgentStatus.working,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          harness.sessionStore.setAgentStatusFilter(AgentStatusFilter.working);
          await tester.pumpAndSettle();
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m1.id, 'pane-3'),
          );
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: harness.sessionStore
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'pane-3',
                  workspaceId: 'ws-1',
                  agentStatus: AgentStatus.done,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m1.id, 'pane-3'),
          );
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();

          // Synchronously remove a covering route over /feed while challenge is pending -> post-frame modal opens without Navigator lock assertion.
          final pushedRoute = MaterialPageRoute<void>(
            builder: (_) => const HerdrScaffold(body: Text('HOSTS ROUTE')),
          );
          navKey.currentState!.push<void>(pushedRoute);
          await tester.pumpAndSettle();
          harness.machineController.connectInteractive(_m1);
          harness.gateway.emitState(
            MachineTransportState(
              machineId: _m1.id,
              phase: ConnectionPhase.awaitingHostKey,
              hostKeyChallenge: HostKeyChallenge(
                correlationId: _m1.id,
                handshakeId: 7,
                hostPortKey: _m1.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                isMismatch: true,
                previousPin: KnownHostPin(
                  hostPortKey: _m1.hostPortKey,
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp1,
                  version: 1,
                  trustedAt: DateTime.utc(2026, 11, 20),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Remote Host Key Changed!'), findsNothing);

          navKey.currentState!.removeRoute(pushedRoute);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Remote Host Key Changed!'), findsOneWidget);
        },
      );

      testWidgets(
        'FEED-SCOPED-WS from ALL HOSTS preserves online SESSION SYNC FAILED banner and open sheets react live',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());

          MachineProfile? diagTarget;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenDiagnostics: (m) => diagTarget = m,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Fail m1 sync while keeping cached snapshot and online connected phase.
          harness.nextSnapshots.remove(_m1.id);
          harness.emitConnectedSyncing(_m1.id);
          await tester.pumpAndSettle();

          // Scope into m1 ws-1 from ALL HOSTS -> online syncError banner stays visible.
          await _scopeWsViaUi(tester, '1:api');
          await tester.pumpAndSettle();
          expect(find.text('SESSION SYNC FAILED · mbp-m3'), findsOneWidget);
          expect(find.text('RESYNC'), findsOneWidget);
          await tester.tap(find.text('SESSION SYNC FAILED · mbp-m3'));
          await tester.pumpAndSettle();
          expect(diagTarget?.id, _m1.id);

          // Open NAV-HOST-SWITCHER and verify live update when m1 syncs back online.
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          expect(find.text('SYNC ERR'), findsOneWidget);
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await tester.pumpAndSettle();
          expect(find.text('SYNC ERR'), findsNothing);
          await tester.tap(_sheetClose());
          await tester.pumpAndSettle();

          // Open NAV-TRIAGE and verify live update when m2 pane clears blocked status.
          await tester.tap(find.text('!2'));
          await tester.pumpAndSettle();
          expect(find.text('NEEDS ATTENTION (2)'), findsOneWidget);
          harness.gateway.emit(
            EventReceived(
              machineId: _m2.id,
              connectionGeneration: harness.sessionStore
                  .stateFor(_m2.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'pane-m2-1',
                  workspaceId: 'ws-m2-1',
                  agentStatus: AgentStatus.working,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('NEEDS ATTENTION (1)'), findsOneWidget);
        },
      );

      testWidgets(
        'Scope switch updates focusedDetailPaneKey for tombstone capture and portrait rotation preserves tombstone over NAV-HOME-EMPTY',
        (tester) async {
          await _setViewport(tester, const Size(844, 390));
          final twoWsSnap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(id: 'ws-a', number: 1, label: 'alpha', activeTabId: 'tab-a'),
              _ws(id: 'ws-b', number: 2, label: 'beta', activeTabId: 'tab-b'),
            ],
            tabs: [
              _tab(id: 'tab-a', wsId: 'ws-a', number: 1, label: ''),
              _tab(id: 'tab-b', wsId: 'ws-b', number: 1, label: ''),
            ],
            panes: [
              _pane(id: 'p-a', wsId: 'ws-a', tabId: 'tab-a', label: 'alpha-1'),
              _pane(id: 'p-b', wsId: 'ws-b', tabId: 'tab-b', label: 'beta-1'),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p-a',
                wsId: 'ws-a',
                tabId: 'tab-a',
                name: 'alpha-1',
              ),
              _agent(
                paneId: 'p-b',
                wsId: 'ws-b',
                tabId: 'tab-b',
                name: 'beta-1',
              ),
            ],
          );
          final harness = _FeedTestHarness(machines: [_m1]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, twoWsSnap);

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-a'),
          );

          // Scope to ws-b -> focusedDetailPaneKey syncs to p-b automatically.
          await _scopeWsViaUi(tester, '2:beta');
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-b'),
          );

          // Close p-b and ws-a -> only retained tombstone remains.
          final gen = harness.sessionStore
              .stateFor(_m1.id)!
              .connectionGeneration;
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen,
              envelope: const EventEnvelope(
                event: EventKind.paneClosed,
                data: PaneClosedEvent(paneId: 'p-b', workspaceId: 'ws-b'),
              ),
            ),
          );
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen,
              envelope: const EventEnvelope(
                event: EventKind.workspaceClosed,
                data: WorkspaceClosedEvent(workspaceId: 'ws-a'),
              ),
            ),
          );
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen,
              envelope: const EventEnvelope(
                event: EventKind.workspaceClosed,
                data: WorkspaceClosedEvent(workspaceId: 'ws-b'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsOneWidget);

          // Rotate to Portrait (390x780) -> tombstone stays visible over NAV-HOME-EMPTY until explicit fold.
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsOneWidget);
          expect(find.text('No open workspaces on active hosts'), findsNothing);

          await tester.tap(find.text('PANE CLOSED ON HOST'));
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsNothing);
          expect(
            find.text('No open workspaces on active hosts'),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'Empty scope clears stale focusedDetailPaneKey, pane_moved on right pane preserves dual split, orphan tombstones stay foldable, and triage reads current layout',
        (tester) async {
          await _setViewport(tester, const Size(1024, 768));
          final snap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-a',
                number: 1,
                label: 'alpha',
                activeTabId: 'tab-a',
                paneCount: 2,
              ),
              _ws(
                id: 'ws-empty',
                number: 2,
                label: 'empty',
                activeTabId: 'tab-empty',
                paneCount: 0,
              ),
            ],
            tabs: [
              _tab(
                id: 'tab-a',
                wsId: 'ws-a',
                number: 1,
                label: '',
                paneCount: 2,
              ),
              _tab(
                id: 'tab-empty',
                wsId: 'ws-empty',
                number: 1,
                label: '',
                paneCount: 0,
              ),
            ],
            panes: [
              _pane(
                id: 'p-a1',
                wsId: 'ws-a',
                tabId: 'tab-a',
                label: 'alpha-1',
                status: AgentStatus.blocked,
              ),
              _pane(
                id: 'p-a2',
                wsId: 'ws-a',
                tabId: 'tab-a',
                label: 'alpha-2',
                status: AgentStatus.working,
              ),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p-a1',
                wsId: 'ws-a',
                tabId: 'tab-a',
                name: 'alpha-1',
                status: AgentStatus.blocked,
              ),
              _agent(
                paneId: 'p-a2',
                wsId: 'ws-a',
                tabId: 'tab-a',
                name: 'alpha-2',
                status: AgentStatus.working,
              ),
            ],
          );
          final harness = _FeedTestHarness(machines: [_m1]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, snap);

          PaneKey? openedOnPortrait;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenAgent: (k) => openedOnPortrait = k,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-a1'),
          );

          // 1. Empty ws-empty is hidden; switching to SHELLS (0) clears focusedDetailPaneKey so closing p-a1 does NOT hijack empty stage.
          expect(find.text('2:empty'), findsNothing);
          await tester.tap(find.text('SHELLS (0)'));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.focusedDetailPaneKey, isNull);
          final gen = harness.sessionStore
              .stateFor(_m1.id)!
              .connectionGeneration;
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen,
              envelope: const EventEnvelope(
                event: EventKind.paneClosed,
                data: PaneClosedEvent(paneId: 'p-a1', workspaceId: 'ws-a'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsNothing);

          // Re-sync two-agent snapshot, return to AGENTS (2), and enter scoped TAB-DUAL-TERM on ws-a.
          await harness.syncMachineLive(_m1.id, snap);
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrEntitySwitchBar),
              matching: find.text('AGENTS (2)'),
            ),
          );
          await tester.pumpAndSettle();
          await _scopeWsViaUi(tester, '1:alpha');
          await tester.pumpAndSettle();
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-a1'),
          );
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m1.id, 'p-a2'),
          );

          // 2. Open NAV-TRIAGE in dual mode, resize to portrait 390x780 while sheet open, tap row directly -> routes to onOpenAgent.
          await tester.tap(find.text('!1'));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text('alpha-1'),
            ),
          );
          await tester.pumpAndSettle();
          expect(openedOnPortrait, PaneKey(_m1.id, 'p-a1'));

          // Return to 1024x768, set BLK filter with 2 blocked panes, enter dual mode again, and move p-a2 into ws-moved -> left stays p-a1, split stays open.
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          harness.sessionStore.setScopedWorkspace(WorkspaceKey(_m1.id, 'ws-a'));
          final gen2 = harness.sessionStore
              .stateFor(_m1.id)!
              .connectionGeneration;
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen2,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'p-a2',
                  workspaceId: 'ws-a',
                  agentStatus: AgentStatus.blocked,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          harness.sessionStore.setAgentStatusFilter(AgentStatusFilter.blocked);
          await tester.pumpAndSettle();
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();

          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen2,
              envelope: EventEnvelope(
                event: EventKind.paneMoved,
                data: PaneMovedEvent(
                  previousPaneId: 'p-a2',
                  previousWorkspaceId: 'ws-a',
                  previousTabId: 'tab-a',
                  pane: _pane(
                    id: 'p-a2-moved',
                    wsId: 'ws-moved',
                    tabId: 'tab-moved',
                    label: 'alpha-2',
                    status: AgentStatus.working,
                  ),
                  createdWorkspace: _ws(
                    id: 'ws-moved',
                    number: 3,
                    label: 'moved',
                    activeTabId: 'tab-moved',
                  ),
                  createdTab: _tab(
                    id: 'tab-moved',
                    wsId: 'ws-moved',
                    number: 1,
                    label: '',
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-a1'),
          );
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m1.id, 'p-a2-moved'),
          );

          // 3. Close moved right pane -> fold right tombstone -> left selection p-a1 & ws-a scope survive!
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen2,
              envelope: const EventEnvelope(
                event: EventKind.paneClosed,
                data: PaneClosedEvent(
                  paneId: 'p-a2-moved',
                  workspaceId: 'ws-moved',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('DISMISS'));
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-a1'),
          );
          expect(
            harness.sessionStore.scopedWorkspaceKey,
            WorkspaceKey(_m1.id, 'ws-a'),
          );
          expect(
            harness.sessionStore.agentStatusFilter,
            AgentStatusFilter.blocked,
          );

          // 4. Close p-a1, ws-a, ws-moved, ws-empty -> fold remaining tombstone -> NAV-HOME-EMPTY.
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen2,
              envelope: const EventEnvelope(
                event: EventKind.workspaceClosed,
                data: WorkspaceClosedEvent(workspaceId: 'ws-a'),
              ),
            ),
          );
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen2,
              envelope: const EventEnvelope(
                event: EventKind.workspaceClosed,
                data: WorkspaceClosedEvent(workspaceId: 'ws-moved'),
              ),
            ),
          );
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen2,
              envelope: const EventEnvelope(
                event: EventKind.workspaceClosed,
                data: WorkspaceClosedEvent(workspaceId: 'ws-empty'),
              ),
            ),
          );
          await tester.pumpAndSettle();

          while (find.text('DISMISS').evaluate().isNotEmpty) {
            await tester.tap(find.text('DISMISS').first);
            await tester.pumpAndSettle();
          }
          expect(
            find.text('No open workspaces on active hosts'),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'Resizing from tablet dual mode to landscape clears split state and deleting right host during triage falls back to master-detail focus',
        (tester) async {
          await _setViewport(tester, const Size(1024, 768));
          final m1Snap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-a',
                number: 1,
                label: 'alpha',
                activeTabId: 'tab-a',
                paneCount: 2,
              ),
              _ws(
                id: 'ws-empty',
                number: 2,
                label: 'empty',
                activeTabId: 'tab-empty',
                paneCount: 0,
              ),
            ],
            tabs: [
              _tab(
                id: 'tab-a',
                wsId: 'ws-a',
                number: 1,
                label: '',
                paneCount: 2,
              ),
              _tab(
                id: 'tab-empty',
                wsId: 'ws-empty',
                number: 1,
                label: '',
                paneCount: 0,
              ),
            ],
            panes: [
              _pane(
                id: 'p-1',
                wsId: 'ws-a',
                tabId: 'tab-a',
                label: 'a-1',
                status: AgentStatus.blocked,
              ),
              _pane(
                id: 'p-3',
                wsId: 'ws-a',
                tabId: 'tab-a',
                label: 'a-3',
                status: AgentStatus.blocked,
              ),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p-1',
                wsId: 'ws-a',
                tabId: 'tab-a',
                name: 'a-1',
                status: AgentStatus.blocked,
              ),
              _agent(
                paneId: 'p-3',
                wsId: 'ws-a',
                tabId: 'tab-a',
                name: 'a-3',
                status: AgentStatus.blocked,
              ),
            ],
          );
          final m2Snap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(id: 'ws-b', number: 1, label: 'beta', activeTabId: 'tab-b'),
            ],
            tabs: [_tab(id: 'tab-b', wsId: 'ws-b', number: 1, label: '')],
            panes: [
              _pane(
                id: 'p-2',
                wsId: 'ws-b',
                tabId: 'tab-b',
                label: 'b-1',
                status: AgentStatus.working,
              ),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p-2',
                wsId: 'ws-b',
                tabId: 'tab-b',
                name: 'b-1',
                status: AgentStatus.working,
              ),
            ],
          );
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, m1Snap);
          await harness.syncMachineLive(_m2.id, m2Snap);

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Enter TAB-DUAL-TERM, open NAV-TRIAGE, delete m2 while open -> JUMP to a-3 stays in master-detail!
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          harness.sessionStore.setDualRightPane(PaneKey(_m2.id, 'p-2'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);

          await tester.tap(find.text('!2'));
          await tester.pumpAndSettle();
          await harness.machineRepo.delete(_m2.id);
          await harness.machineController.reloadStores();
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text('a-3'),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsNothing);
          expect(harness.sessionStore.dualRightPaneKey, isNull);
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-3'),
          );

          // Re-add m2, enter SPLIT 2, resize to landscape (844x390), switch to SHELLS (0) -> clears focusedDetailPaneKey & dualRightPaneKey cleanly.
          await harness.machineRepo.save(_m2);
          await harness.machineController.reloadStores();
          await harness.syncMachineLive(_m2.id, m2Snap);
          await tester.pumpAndSettle();
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();

          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          await tester.tap(find.text('SHELLS (0)'));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.focusedDetailPaneKey, isNull);
          expect(harness.sessionStore.dualRightPaneKey, isNull);
        },
      );

      testWidgets(
        'NAV-P5 verbatim TabInfo.label + live tab_renamed, empty-entity VIEW SHELLS CTA, topbar-tap TopSheet dismiss, and targeted RESYNC',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();

          final verbatimSnap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(id: 'ws-s', number: 1, label: 'ops', activeTabId: 'tab-free'),
            ],
            tabs: [
              _tab(id: 'tab-free', wsId: 'ws-s', number: 1, label: '[free]'),
              _tab(id: 'tab-num', wsId: 'ws-s', number: 2, label: '1'),
            ],
            panes: [
              _pane(
                id: 'p-free',
                wsId: 'ws-s',
                tabId: 'tab-free',
                label: 'bash',
              ),
              _pane(id: 'p-num', wsId: 'ws-s', tabId: 'tab-num', label: 'zsh'),
            ],
            layouts: const [],
            agents: const [],
          );
          await harness.syncMachineLive(_m1.id, verbatimSnap);

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // m1 is live with 0 Agents and 2 Shells, m2 is offline (inline row, not empty live).
          // Scope to m1 -> shows empty-entity VIEW SHELLS (2) CTA rather than NAV-HOME-EMPTY.
          // Ctrl+R resyncs only the eligible hosts in scope (m1 live, m2 offline).
          harness.gateway.sentCommands.clear();
          await _sendCtrlR(tester);
          expect(
            harness.gateway.sentCommands.whereType<FetchSessionSnapshot>().map(
              (c) => c.machineId,
            ),
            [_m1.id],
          );

          // Select offline m2 in the switcher -> Ctrl+R finds 0 eligible hosts.
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          await tester.tap(find.text('linux-dev').last);
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsNothing);
          harness.gateway.sentCommands.clear();
          await _sendCtrlR(tester);
          expect(
            harness.gateway.sentCommands.whereType<FetchSessionSnapshot>(),
            isEmpty,
          );

          // Scope to m1 -> shows VIEW SHELLS (2) CTA; tapping opens SHELLS with verbatim [free] and 1!
          harness.sessionStore.setHostScope(_m1.id);
          await tester.pumpAndSettle();
          expect(find.text('VIEW SHELLS (2)'), findsOneWidget);
          await tester.tap(find.text('VIEW SHELLS (2)'));
          await tester.pumpAndSettle();
          expect(find.text('[free]'), findsOneWidget);
          expect(find.text('1'), findsOneWidget);

          // Live tab_renamed updates verbatim label immediately.
          final gen = harness.sessionStore
              .stateFor(_m1.id)!
              .connectionGeneration;
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen,
              envelope: const EventEnvelope(
                event: EventKind.tabRenamed,
                data: TabRenamedEvent(
                  tabId: 'tab-free',
                  workspaceId: 'ws-s',
                  label: '  PR-14 review  ',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('  PR-14 review  '), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P5 Portrait 2-view flow: PopScope back, PageStorageKey scroll, agent switcher, 2-finger swipe lock+centroid-reset+latch, rotation continuity, and cross-entity SPLIT 2',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();

          final snapCross = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(id: 'ws-1', number: 1, label: 'api', activeTabId: 't-a'),
              _ws(id: 'ws-2', number: 2, label: 'mob', activeTabId: 't-s'),
            ],
            tabs: [
              _tab(id: 't-a', wsId: 'ws-1', number: 1, label: 'dup-title'),
              _tab(id: 't-a2', wsId: 'ws-1', number: 2, label: 'agent-two'),
              _tab(id: 't-a3', wsId: 'ws-2', number: 1, label: 'dup-title'),
              _tab(id: 't-s', wsId: 'ws-2', number: 2, label: '[free]'),
            ],
            panes: [
              _pane(
                id: 'p-a1',
                wsId: 'ws-1',
                tabId: 't-a',
                label: 'ignored',
                status: AgentStatus.blocked,
              ),
              _pane(
                id: 'p-a2',
                wsId: 'ws-1',
                tabId: 't-a2',
                label: 'ignored-2',
                status: AgentStatus.working,
              ),
              _pane(
                id: 'p-a3',
                wsId: 'ws-2',
                tabId: 't-a3',
                label: 'ignored-3',
                status: AgentStatus.idle,
              ),
              _pane(id: 'p-s1', wsId: 'ws-2', tabId: 't-s', label: 'bash'),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p-a1',
                wsId: 'ws-1',
                tabId: 't-a',
                name: 'AgentName',
                status: AgentStatus.blocked,
              ),
              _agent(
                paneId: 'p-a2',
                wsId: 'ws-1',
                tabId: 't-a2',
                name: 'AgentTwo',
                status: AgentStatus.working,
              ),
              _agent(
                paneId: 'p-a3',
                wsId: 'ws-2',
                tabId: 't-a3',
                name: 'AgentThree',
                status: AgentStatus.idle,
              ),
            ],
          );
          final snapDupM2 = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(id: 'ws-m2', number: 3, label: 'prod', activeTabId: 't-m2'),
            ],
            tabs: [
              _tab(id: 't-m2', wsId: 'ws-m2', number: 1, label: 'dup-title'),
            ],
            panes: [
              _pane(id: 'p-m2', wsId: 'ws-m2', tabId: 't-m2', label: 'raw'),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p-m2',
                wsId: 'ws-m2',
                tabId: 't-m2',
                name: 'DupM2',
              ),
            ],
          );
          await harness.syncMachineLive(_m1.id, snapCross);
          await harness.syncMachineLive(_m2.id, snapDupM2);

          final vControllers = <String, ScrollController>{};
          final hControllers = <String, ScrollController>{};
          addTearDown(() {
            for (final c in vControllers.values) {
              c.dispose();
            }
            for (final c in hControllers.values) {
              c.dispose();
            }
          });
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                paneBodyBuilder: (ctx, args) {
                  final vc = vControllers.putIfAbsent(
                    args.pane.paneId,
                    ScrollController.new,
                  );
                  final hc = hControllers.putIfAbsent(
                    args.pane.paneId,
                    ScrollController.new,
                  );
                  final list = ListView.builder(
                    controller: vc,
                    itemCount: 30,
                    itemBuilder: (_, i) => SizedBox(
                      height: 40,
                      child: SingleChildScrollView(
                        controller: i == 0 ? hc : null,
                        scrollDirection: Axis.horizontal,
                        child: Text('line-$i-${args.pane.paneId} ${'X' * 120}'),
                      ),
                    ),
                  );
                  return args.isMultiOpen
                      ? SizedBox(height: 200, child: list)
                      : list;
                },
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Expand p-a1 inline in Vue 1, then tap `open-in-full` to open Vue 2 Fullscreen.
          await tester.tap(find.text('dup-title').first);
          await tester.pumpAndSettle();
          await tester.tap(byHerdrIcon(HerdrIconName.openInFull));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.textContaining('1/4'), findsOneWidget);

          // The switcher's next half steps to agent-two (`2/4`); there is no
          // header (the top bar is the header) to swipe any more.
          expect(find.byType(FeedAccordionHeader), findsNothing);
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_next')),
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/4'), findsOneWidget);

          // Rotation continuity from non-first pane (2/4 = p-a2):
          // Portrait Fullscreen (p-a2) -> Landscape LAND-TERM-FULL (p-a2) -> Portrait Vue 2 (2/4).
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(
            harness.sessionStore.focusedDetailPaneKey,
            PaneKey(_m1.id, 'p-a2'),
          );
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.textContaining('2/4'), findsOneWidget);

          // Verify 1-finger horizontal RAW scroll + 1-finger vertical scrollback both move (> 0),
          // then 2-finger swipe (including vertical delta!) locks vertical scrolling cleanly while switching 2/4 -> 1/4,
          // and replacing a finger or adding a 3rd finger before lifting all fingers cannot fire a 2nd switch!
          final vScroll = vControllers['p-a2']!;
          final hScroll = hControllers['p-a2']!;
          await tester.dragFrom(
            tester.getTopLeft(find.textContaining('line-0-p-a2').first) +
                const Offset(40, 10),
            const Offset(-100, 0),
          );
          await tester.pumpAndSettle();
          expect(hScroll.offset, greaterThan(0));

          await tester.drag(find.byType(ListView).first, const Offset(0, -120));
          await tester.pumpAndSettle();
          expect(vScroll.offset, greaterThan(0));
          final vBefore2Finger = vScroll.offset;

          // Pre-switch finger replacement must reset origin (avoiding carrying +40dp into +15dp = +55dp):
          final bodyCenter = tester.getCenter(find.byType(ListView).first);
          final p1 = await tester.startGesture(bodyCenter, pointer: 101);
          await p1.moveBy(const Offset(0, -40));
          await tester.pump();
          final p2 = await tester.startGesture(
            bodyCenter + const Offset(20, 0),
            pointer: 102,
          );
          await tester.pump();
          final vAfterLockStart = vScroll.offset;
          expect(vAfterLockStart, greaterThanOrEqualTo(vBefore2Finger));
          await p1.moveBy(const Offset(0, -60));
          await p2.moveBy(const Offset(0, -60));
          await tester.pump();
          expect(vScroll.offset, equals(vAfterLockStart));

          // Move 2 fingers +40dp (below 48dp), lift p2 while p1 stays down & drags vertically ->
          // vertical scroll must stay locked (including effective physics) across the 1-pointer interval until ALL fingers lift!
          await p1.moveBy(const Offset(40, 0));
          await p2.moveBy(const Offset(40, 0));
          await tester.pump();
          await p2.up();
          await tester.pump();
          expect(
            vScroll.position.physics.shouldAcceptUserOffset(vScroll.position),
            isFalse,
          );
          await p1.moveBy(const Offset(0, -40));
          await tester.pump();
          expect(vScroll.offset, equals(vAfterLockStart));
          final p2b = await tester.startGesture(
            bodyCenter + const Offset(25, 0),
            pointer: 104,
          );
          await tester.pump();
          await p1.moveBy(const Offset(15, 0));
          await p2b.moveBy(const Offset(15, 0));
          await tester.pump();
          expect(find.textContaining('2/4'), findsOneWidget);

          // Now move +55dp -> triggers single switch back to 1/4!
          await p1.moveBy(const Offset(55, 0));
          await p2b.moveBy(const Offset(55, 0));
          await tester.pump();
          expect(find.textContaining('1/4'), findsOneWidget);

          // Lift p2b while p1 stays down, add p3, drag left -> latch stays latched until all fingers lift!
          await p2b.up();
          await tester.pump();
          final p3 = await tester.startGesture(
            bodyCenter + const Offset(40, 0),
            pointer: 103,
          );
          await tester.pump();
          await p1.moveBy(const Offset(-120, 0));
          await p3.moveBy(const Offset(-120, 0));
          await tester.pump();
          await p1.up();
          await p3.up();
          await tester.pumpAndSettle();
          expect(find.textContaining('1/4'), findsOneWidget);
          final vScrollAfterLift = vControllers['p-a1']!;
          expect(
            vScrollAfterLift.position.physics.shouldAcceptUserOffset(
              vScrollAfterLift.position,
            ),
            isTrue,
          );

          // Rotation continuity + clearing _openedFromFullscreen via ‹ RAIL:
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsNothing);
          expect(find.text('AGENTS (4)'), findsWidgets);

          // Re-enter Vue 2, then simulate PopScope system back -> returns to Vue 1 preserving expanded p-a1!
          await tester.tap(byHerdrIcon(HerdrIconName.openInFull));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          final NavigatorState nav = tester.state(find.byType(Navigator));
          await nav.maybePop();
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsNothing);
          expect(
            harness.sessionStore.expandedPaneKeys,
            contains(PaneKey(_m1.id, 'p-a1')),
          );

          // Cross-entity SPLIT 2 + duplicate-label Semantics in .pane-swap-bar:
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();

          // Swap bar contains duplicate 'dup-title' (`m1 #2` + `m2 #3`) + '[free]' shell!
          final semHandle = tester.ensureSemantics();
          expect(find.text('[free]'), findsOneWidget);
          expect(
            find.bySemanticsLabel(RegExp('dup-title, linux-dev · #3')),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(RegExp('dup-title, mbp-m3 · #2')),
            findsOneWidget,
          );
          semHandle.dispose();
        },
      );

      testWidgets(
        'NAV-P5 edge invariants: overflowing title in the switcher, scoped RUN expiry, released-agent stage survival, tombstone across rail switch, rapid Vue toggle GlobalKey safety, pending read ownership, mixed all/ CTA, TopSheet rotation, Landscape chips',
        (tester) async {
          final m1 = _machine(
            id: 'aaaa1111-1111-4111-8111-111111111111',
            name: 'mbp-m3',
            host: 'mbp.ts.net',
            sessionName: 'work',
          );
          final m2 = _machine(
            id: 'bbbb2222-2222-4222-8222-222222222222',
            name: 'linux-dev',
            host: 'linux.ts.net',
            sessionName: 'ops',
          );
          final m1Pin = KnownHostPin(
            hostPortKey: m1.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            version: 1,
            trustedAt: DateTime.utc(2026, 11, 24),
          );

          const longTitle =
              'very-long-verbatim-tab-label-that-overflows-fullscreen-header-0123456789-abcdef';
          final snapM1 = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-1',
                number: 1,
                label: 'api',
                status: AgentStatus.working,
                paneCount: 3,
              ),
              _ws(
                id: 'ws-2',
                number: 2,
                label: 'web',
                status: AgentStatus.blocked,
                paneCount: 1,
              ),
            ],
            tabs: [
              _tab(
                id: 't1',
                wsId: 'ws-1',
                number: 1,
                label: longTitle,
                focused: true,
                paneCount: 2,
                status: AgentStatus.working,
              ),
              _tab(
                id: 't2',
                wsId: 'ws-1',
                number: 2,
                label: 'tab-two',
                paneCount: 1,
                status: AgentStatus.blocked,
              ),
              _tab(
                id: 't3',
                wsId: 'ws-2',
                number: 1,
                label: 'web-tab',
                paneCount: 1,
                status: AgentStatus.blocked,
              ),
            ],
            panes: [
              _pane(
                id: 'p1',
                wsId: 'ws-1',
                tabId: 't1',
                label: 'p1',
                status: AgentStatus.working,
                focused: true,
              ),
              _pane(
                id: 'p2',
                wsId: 'ws-1',
                tabId: 't2',
                label: 'p2',
                status: AgentStatus.blocked,
              ),
              _pane(
                id: 'p-sh',
                wsId: 'ws-1',
                tabId: 't1',
                label: 'sh',
                status: AgentStatus.idle,
              ),
              _pane(
                id: 'p3',
                wsId: 'ws-2',
                tabId: 't3',
                label: 'p3',
                status: AgentStatus.blocked,
              ),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'p1',
                wsId: 'ws-1',
                tabId: 't1',
                name: 'Claude',
                status: AgentStatus.working,
              ),
              _agent(
                paneId: 'p2',
                wsId: 'ws-1',
                tabId: 't2',
                name: 'Codex',
                status: AgentStatus.blocked,
              ),
              _agent(
                paneId: 'p3',
                wsId: 'ws-2',
                tabId: 't3',
                name: 'Claude',
                status: AgentStatus.blocked,
              ),
            ],
            focusedWorkspaceId: 'ws-1',
            focusedTabId: 't1',
            focusedPaneId: 'p1',
          );

          final snapM2 = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-m2',
                number: 3,
                label: 'ops',
                status: AgentStatus.working,
                paneCount: 1,
              ),
            ],
            tabs: [
              _tab(
                id: 'tm2',
                wsId: 'ws-m2',
                number: 1,
                label: 'remote-agent',
                paneCount: 1,
                status: AgentStatus.working,
              ),
            ],
            panes: [
              _pane(
                id: 'pm2',
                wsId: 'ws-m2',
                tabId: 'tm2',
                label: 'pm2',
                status: AgentStatus.working,
              ),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'pm2',
                wsId: 'ws-m2',
                tabId: 'tm2',
                name: 'Claude',
                status: AgentStatus.working,
              ),
            ],
            focusedWorkspaceId: 'ws-m2',
            focusedTabId: 'tm2',
            focusedPaneId: 'pm2',
          );

          // 1. Landscape single-host shows HOST and WS chips (`LAND-FEED-SPLIT`).
          await _setViewport(tester, const Size(844, 390));
          final singleHostHarness = _FeedTestHarness(
            machines: [m1],
            pins: [m1Pin],
          );
          addTearDown(singleHostHarness.dispose);
          await singleHostHarness.initialize();
          await singleHostHarness.syncMachineLive(m1.id, snapM1);
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: singleHostHarness.sessionStore,
                machineController: singleHostHarness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final stageHeader = tester.widget<FeedStageHeader>(
            find.byType(FeedStageHeader),
          );
          expect(stageHeader.showHostChip, isTrue);
          expect(stageHeader.showWorkspaceChip, isTrue);

          // 2. Scoped RUN filter + released-agent survival keeps stage live even while RUN is active!
          singleHostHarness.sessionStore.setScopedWorkspace(
            WorkspaceKey(m1.id, 'ws-1'),
          );
          singleHostHarness.sessionStore.setAgentStatusFilter(
            AgentStatusFilter.working,
          );
          singleHostHarness.sessionStore.setFocusedDetailPane(
            PaneKey(m1.id, 'p1'),
          );
          await tester.pumpAndSettle();
          singleHostHarness.gateway.emit(
            EventReceived(
              machineId: m1.id,
              connectionGeneration: 1,
              envelope: const EventEnvelope(
                event: EventKind.paneAgentDetected,
                data: PaneAgentDetectedEvent(
                  paneId: 'p1',
                  workspaceId: 'ws-1',
                  released: true,
                  finalStatus: AgentStatus.idle,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<FeedStageHeader>(find.byType(FeedStageHeader))
                .agent
                .key,
            PaneKey(m1.id, 'p1'),
          );

          // 3. Stage tombstone stays mounted when switching split rail between AGENTS and SHELLS!
          singleHostHarness.gateway.emit(
            EventReceived(
              machineId: m1.id,
              connectionGeneration: 1,
              envelope: const EventEnvelope(
                event: EventKind.paneClosed,
                data: PaneClosedEvent(paneId: 'p1', workspaceId: 'ws-1'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsOneWidget);
          await tester.tap(find.textContaining('SHELLS ('));
          await tester.pumpAndSettle();
          expect(find.text('PANE CLOSED ON HOST'), findsOneWidget);
          expect(
            singleHostHarness.sessionStore.focusedDetailPaneKey,
            PaneKey(m1.id, 'p1'),
          );
          await tester.tap(find.text('DISMISS'));
          await tester.pumpAndSettle();

          // 4. Portrait: overflowing header title, scoped RUN expiry, rapid toggle GlobalKey safety, pending read ownership, & TopSheet rotation!
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();

          final twoHostHarness = _FeedTestHarness(
            machines: [m1, m2],
            pins: [
              m1Pin,
              KnownHostPin(
                hostPortKey: m2.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                version: 1,
                trustedAt: DateTime.utc(2026, 11, 24),
              ),
            ],
          );
          addTearDown(twoHostHarness.dispose);
          await twoHostHarness.initialize();
          final twoHostCoord = PaneStreamCoordinator(
            sessionStore: twoHostHarness.sessionStore,
            transportPool: twoHostHarness.pool,
          );
          addTearDown(twoHostCoord.dispose);

          final openStreamPanes = <PaneKey>[];
          int? lastP1StreamGen;
          final initialP1ReadGate = Completer<PaneReadResult>();
          Completer<PaneReadResult>? p1ReadGate = initialP1ReadGate;
          twoHostHarness.gateway.onCommand = (cmd, gw) {
            if (cmd is FetchSessionSnapshot) {
              gw.emit(
                SessionSnapshotResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  snapshot: twoHostHarness.nextSnapshots[cmd.machineId],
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
              final subPaneId =
                  (cmd.subscriptions.first.toJson()['pane_id'] as String?) ??
                  '';
              openStreamPanes.add(PaneKey(cmd.machineId, subPaneId));
              if (subPaneId == 'p1') {
                lastP1StreamGen = cmd.streamGeneration;
              }
              gw.emit(
                PaneSubscriptionOpenResult(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  connectionGeneration: 1,
                  streamGeneration: cmd.streamGeneration,
                ),
              );
              unawaited(
                Future<void>.delayed(
                  Duration.zero,
                  () => gw.emit(
                    PaneSubscriptionEventNotification(
                      PaneSubscriptionStarted(
                        machineId: cmd.machineId,
                        connectionGeneration: 1,
                        streamGeneration: cmd.streamGeneration,
                      ),
                    ),
                  ),
                ),
              );
            } else if (cmd is ReadPaneOutput) {
              final activeGate = cmd.paneId == 'p1' ? p1ReadGate : null;
              if (activeGate != null && !activeGate.isCompleted) {
                p1ReadGate = null;
                unawaited(
                  activeGate.future.then(
                    (res) => gw.emit(
                      PaneReadResponse(
                        callId: cmd.callId,
                        machineId: cmd.machineId,
                        result: res,
                      ),
                    ),
                    onError: (Object err) => gw.emit(
                      PaneReadResponse(
                        callId: cmd.callId,
                        machineId: cmd.machineId,
                        rpcError: err is HerdrRpcError ? err : null,
                      ),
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
                      tabId: 't2',
                      source: ReadSource.recentUnwrapped,
                      format: ReadFormat.text,
                      text: 'ok',
                      revision: 100,
                      truncated: false,
                    ),
                  ),
                );
              }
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
          await twoHostHarness.syncMachineLive(m1.id, snapM1);
          await twoHostHarness.syncMachineLive(m2.id, snapM2);

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: twoHostHarness.sessionStore,
                machineController: twoHostHarness.machineController,
                paneStreamCoordinator: twoHostCoord,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Expand p1 (starts pending ReadPaneOutput), switch to p2 Fullscreen and fail p1's stale read
          // BEFORE pumping the next frame -> NO tombstone created for p1!
          twoHostHarness.sessionStore.expandPane(PaneKey(m1.id, 'p1'));
          await tester.pumpAndSettle();
          twoHostHarness.sessionStore.openFullscreenPane(PaneKey(m1.id, 'p2'));
          initialP1ReadGate.completeError(
            const HerdrRpcError(code: 'not_found', message: 'gone'),
          );
          await tester.pumpAndSettle();
          expect(twoHostHarness.sessionStore.closedPaneTombstones, isEmpty);

          // Fold & re-expand p1 with a fresh pending read, switch AGENTS -> SHELLS and fail p1
          // BEFORE pumping the next frame -> NO tombstone created for p1 either!
          twoHostHarness.sessionStore.setFullscreenPane(null);
          twoHostHarness.sessionStore.foldPane(PaneKey(m1.id, 'p1'));
          await tester.pumpAndSettle();
          final preEntityReadGate = Completer<PaneReadResult>();
          p1ReadGate = preEntityReadGate;
          twoHostHarness.sessionStore.expandPane(PaneKey(m1.id, 'p1'));
          await tester.pumpAndSettle();
          expect(p1ReadGate, isNull);
          twoHostHarness.sessionStore.setEntityView(FeedEntityView.shells);
          preEntityReadGate.completeError(
            const HerdrRpcError(code: 'not_found', message: 'gone'),
          );
          await tester.pumpAndSettle();
          expect(twoHostHarness.sessionStore.closedPaneTombstones, isEmpty);
          twoHostHarness.sessionStore.foldPane(PaneKey(m1.id, 'p1'));
          twoHostHarness.sessionStore.setEntityView(FeedEntityView.agents);
          await tester.pumpAndSettle();

          // Fold expanded p1 (keeping focusedDetailPaneKey == p1!) with pending read failing
          // BEFORE pumping the next frame -> NO tombstone created for folded p1 either!
          final preFoldReadGate = Completer<PaneReadResult>();
          p1ReadGate = preFoldReadGate;
          twoHostHarness.sessionStore.setFocusedDetailPane(
            PaneKey(m1.id, 'p1'),
          );
          twoHostHarness.sessionStore.expandPane(PaneKey(m1.id, 'p1'));
          await tester.pumpAndSettle();
          expect(p1ReadGate, isNull);
          twoHostHarness.sessionStore.foldPane(PaneKey(m1.id, 'p1'));
          preFoldReadGate.completeError(
            const HerdrRpcError(code: 'not_found', message: 'gone'),
          );
          await tester.pumpAndSettle();
          expect(twoHostHarness.sessionStore.closedPaneTombstones, isEmpty);

          // Rapid Vue 1 <-> Vue 2 AND rapid AGENTS -> SHELLS -> AGENTS mid-crossfade cause zero GlobalKey assertion!
          twoHostHarness.sessionStore.setFullscreenPane(null);
          await tester.pump(const Duration(milliseconds: 50));
          twoHostHarness.sessionStore.openFullscreenPane(PaneKey(m1.id, 'p2'));
          await tester.pump(const Duration(milliseconds: 50));
          twoHostHarness.sessionStore.setFullscreenPane(null);
          await tester.pumpAndSettle();
          twoHostHarness.sessionStore.setEntityView(FeedEntityView.shells);
          await tester.pump(const Duration(milliseconds: 50));
          twoHostHarness.sessionStore.setEntityView(FeedEntityView.agents);
          await tester.pump(const Duration(milliseconds: 50));
          twoHostHarness.sessionStore.setEntityView(FeedEntityView.shells);
          await tester.pump(const Duration(milliseconds: 50));
          twoHostHarness.sessionStore.setEntityView(FeedEntityView.agents);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // Portrait Fullscreen -> Landscape -> Portrait keeps p1's targeted stream open without close/reopen gap,
          // AND with longTitle in Fullscreen, STREAM DEGRADED remains visible & tappable for retry!
          twoHostHarness.sessionStore.foldPane(PaneKey(m1.id, 'p1'));
          await tester.pumpAndSettle();
          twoHostHarness.sessionStore.setHostScope(m1.id);
          twoHostHarness.sessionStore.setScopedWorkspace(
            WorkspaceKey(m1.id, 'ws-1'),
          );
          twoHostHarness.sessionStore.openFullscreenPane(PaneKey(m1.id, 'p1'));
          await tester.pumpAndSettle();
          expect(lastP1StreamGen, isNotNull);
          expect(
            twoHostCoord.slotStateFor(PaneKey(m1.id, 'p1')).streamGeneration,
            lastP1StreamGen,
          );
          twoHostHarness.gateway.emit(
            PaneSubscriptionEventNotification(
              PaneSubscriptionError(
                machineId: m1.id,
                connectionGeneration: 1,
                streamGeneration: lastP1StreamGen!,
                error: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.timeout,
                  message: 'lost',
                  isRetryable: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            twoHostCoord.slotStateFor(PaneKey(m1.id, 'p1')).isDegraded,
            isTrue,
          );
          // Fullscreen has no header chip: the meta line ends with the warn
          // `· STREAM DEGRADED`, and a tap on it retries the stream.
          expect(find.text('· STREAM DEGRADED'), findsOneWidget);
          expect(find.text('STREAM DEGRADED'), findsNothing);
          expect(
            tester.getRect(find.text('· STREAM DEGRADED')).right,
            lessThanOrEqualTo(390.0),
          );
          await tester.tap(find.text('· STREAM DEGRADED'));
          await tester.pumpAndSettle();
          expect(
            twoHostCoord.slotStateFor(PaneKey(m1.id, 'p1')).isLive,
            isTrue,
          );

          openStreamPanes.clear();
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(openStreamPanes, isEmpty);
          expect(
            twoHostCoord.slotStateFor(PaneKey(m1.id, 'p1')).isLive,
            isTrue,
          );
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(openStreamPanes, isEmpty);
          expect(
            twoHostCoord.slotStateFor(PaneKey(m1.id, 'p1')).isLive,
            isTrue,
          );

          // The switcher's next half steps p1 -> p2 (`AGENT 1/2 -> 2/2`), the
          // overflowing title ellipsizes inside the bar.
          expect(find.text('AGENT 1/2'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_next')),
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/2'), findsOneWidget);

          // Enable RUN filter with both p1 & p2 working, then flip p1 -> done while p2 remains RUN ->
          // the open p1 keeps its position in the switcher (`1/2`, counted) and next reaches p2 (`1/1`),
          // which in turn stays counted at `1/1` once it also stops matching RUN!
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_previous')),
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 1/2'), findsOneWidget);
          twoHostHarness.gateway.emit(
            EventReceived(
              machineId: m1.id,
              connectionGeneration: 1,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'p2',
                  workspaceId: 'ws-1',
                  agentStatus: AgentStatus.working,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          twoHostHarness.sessionStore.setAgentStatusFilter(
            AgentStatusFilter.working,
          );
          await tester.pumpAndSettle();
          twoHostHarness.gateway.emit(
            EventReceived(
              machineId: m1.id,
              connectionGeneration: 1,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'p1',
                  workspaceId: 'ws-1',
                  agentStatus: AgentStatus.done,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 1/2'), findsOneWidget);
          // Rotate expired RUN fullscreen pane Portrait -> Tablet, tap already-selected RUN filter -> Portrait:
          // must stay pinned to p1 in Portrait Fullscreen (no-op filter tap must NOT drop _openedFromFullscreen)!
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          expect(
            twoHostHarness.sessionStore.focusedDetailPaneKey,
            PaneKey(m1.id, 'p1'),
          );
          expect(
            twoHostCoord.slotStateFor(PaneKey(m1.id, 'p1')).isLive,
            isTrue,
          );
          await tester.tap(find.textContaining('RUN ('));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(
            twoHostHarness.sessionStore.focusedDetailPaneKey,
            PaneKey(m1.id, 'p1'),
          );
          expect(
            twoHostHarness.sessionStore.fullscreenPaneKey,
            PaneKey(m1.id, 'p1'),
          );
          // the retained p1 kept its position through the rotation
          expect(find.text('AGENT 1/2'), findsOneWidget);

          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_next')),
          );
          await tester.pumpAndSettle();
          // p1 left the RUN set but stays in the switcher until Fullscreen closes.
          expect(find.text('AGENT 2/2'), findsOneWidget);
          expect(find.text('tab-two'), findsWidgets);

          twoHostHarness.gateway.emit(
            EventReceived(
              machineId: m1.id,
              connectionGeneration: 1,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'p2',
                  workspaceId: 'ws-1',
                  agentStatus: AgentStatus.done,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          // p2 left RUN too: both stay (visited), so previous still reaches p1.
          expect(find.text('AGENT 2/2'), findsOneWidget);
          final bothKept = tester.widget<FeedAgentSwitcher>(
            find.byType(FeedAgentSwitcher),
          );
          expect(bothKept.onPrevious, isNotNull);
          // Revisiting the retained p1 keeps the RUN filter (the sequence stays).
          expect(
            twoHostHarness.sessionStore.agentStatusFilter,
            AgentStatusFilter.working,
          );
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_previous')),
          );
          await tester.pumpAndSettle();
          expect(
            twoHostHarness.sessionStore.fullscreenPaneKey,
            PaneKey(m1.id, 'p1'),
          );
          expect(
            twoHostHarness.sessionStore.agentStatusFilter,
            AgentStatusFilter.working,
          );
          expect(find.text('AGENT 1/2'), findsOneWidget);

          // Open HerdrTopSheet (WS-DETAIL), then rotate Portrait (40dp) -> Landscape (32dp) -> scrim/sheet top updates cleanly without gap!
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          final sheetTopBefore = tester
              .getTopLeft(find.byType(HerdrTopSheet))
              .dy;
          expect(sheetTopBefore, 40.0);
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          final sheetTopAfter = tester
              .getTopLeft(find.byType(HerdrTopSheet))
              .dy;
          expect(sheetTopAfter, 32.0);
          await tester.tap(_sheetClose());
          await tester.pumpAndSettle();

          // 5. Mixed all/ mode: live Shells-only host + offline host still displays VIEW SHELLS (1)!
          await _setViewport(tester, const Size(390, 780));
          final mixedHarness = _FeedTestHarness(
            machines: [m1, m2],
            pins: [m1Pin],
          );
          addTearDown(mixedHarness.dispose);
          await mixedHarness.initialize();
          final shellsOnlySnap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-s1',
                number: 1,
                label: 'sh',
                status: AgentStatus.idle,
                paneCount: 1,
              ),
            ],
            tabs: [_tab(id: 'ts1', wsId: 'ws-s1', number: 1, label: 'zsh')],
            panes: [
              _pane(id: 'ps1', wsId: 'ws-s1', tabId: 'ts1', label: 'zsh'),
            ],
            layouts: const [],
            agents: const [],
            focusedWorkspaceId: 'ws-s1',
            focusedTabId: 'ts1',
            focusedPaneId: 'ps1',
          );
          await mixedHarness.syncMachineLive(m1.id, shellsOnlySnap);
          mixedHarness.gateway.emitState(
            MachineTransportState(
              machineId: m2.id,
              phase: ConnectionPhase.disconnected,
              connectionGeneration: 0,
            ),
          );
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: mixedHarness.sessionStore,
                machineController: mixedHarness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('VIEW SHELLS (1)'), findsOneWidget);

          // 6a. Genuinely fresh Tablet mount (new widget State) with stale fullscreenPaneKey: ps1
          //     and existing focusedDetailPaneKey: ps2 -> ps2 wins on frame 1 (ps1ReadCount == 0),
          //     fullscreenPaneKey clears cleanly, and SPLIT 2 reads both ps2 & ps1 without blocking!
          await _setViewport(tester, const Size(1024, 768));
          final tabletHarness = _FeedTestHarness(machines: [m1], pins: [m1Pin]);
          addTearDown(tabletHarness.dispose);
          await tabletHarness.initialize();
          final tabletCoord = PaneStreamCoordinator(
            sessionStore: tabletHarness.sessionStore,
            transportPool: tabletHarness.pool,
          );
          addTearDown(tabletCoord.dispose);
          final tabletOpenedSubs = <String>[];
          var ps1ReadCount = 0;
          Completer<PaneReadResult>? ps1ReadGate;
          final prevTabletHandler = tabletHarness.gateway.onCommand;
          tabletHarness.gateway.onCommand = (cmd, gw) {
            if (cmd is OpenPaneSubscription) {
              final subPaneId =
                  (cmd.subscriptions.first.toJson()['pane_id'] as String?) ??
                  '';
              tabletOpenedSubs.add(subPaneId);
              gw.emit(
                PaneSubscriptionOpenResult(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  connectionGeneration: 1,
                  streamGeneration: cmd.streamGeneration,
                ),
              );
              return;
            }
            if (cmd is ReadPaneOutput) {
              if (cmd.paneId == 'ps1') {
                ps1ReadCount++;
                final gate = ps1ReadGate;
                if (gate != null && !gate.isCompleted) {
                  ps1ReadGate = null;
                  unawaited(
                    gate.future.then(
                      (res) => gw.emit(
                        PaneReadResponse(
                          callId: cmd.callId,
                          machineId: cmd.machineId,
                          result: res,
                        ),
                      ),
                      onError: (Object err) => gw.emit(
                        PaneReadResponse(
                          callId: cmd.callId,
                          machineId: cmd.machineId,
                          rpcError: err is HerdrRpcError ? err : null,
                        ),
                      ),
                    ),
                  );
                  return;
                }
              }
              gw.emit(
                PaneReadResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  result: PaneReadResult(
                    paneId: cmd.paneId,
                    workspaceId: 'ws-s1',
                    tabId: 'ts1',
                    source: ReadSource.recentUnwrapped,
                    format: ReadFormat.text,
                    text: '${cmd.paneId} dual output',
                    revision: 100,
                    truncated: false,
                  ),
                ),
              );
              return;
            }
            prevTabletHandler?.call(cmd, gw);
          };
          final dualShellsSnap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-s1',
                number: 1,
                label: 'sh',
                status: AgentStatus.idle,
                paneCount: 2,
              ),
            ],
            tabs: [
              _tab(
                id: 'ts1',
                wsId: 'ws-s1',
                number: 1,
                label: 'zsh',
                paneCount: 2,
              ),
            ],
            panes: [
              _pane(id: 'ps1', wsId: 'ws-s1', tabId: 'ts1', label: 'zsh'),
              _pane(id: 'ps2', wsId: 'ws-s1', tabId: 'ts1', label: 'bash'),
            ],
            layouts: const [],
            agents: const [],
            focusedWorkspaceId: 'ws-s1',
            focusedTabId: 'ts1',
            focusedPaneId: 'ps1',
          );
          await tabletHarness.syncMachineLive(m1.id, dualShellsSnap);
          tabletCoord.setRouteActive(false);
          tabletHarness.sessionStore.setEntityView(FeedEntityView.shells);
          tabletHarness.sessionStore.setFocusedDetailPane(
            PaneKey(m1.id, 'ps2'),
          );
          tabletHarness.sessionStore.setDualRightPane(PaneKey(m1.id, 'ps1'));
          tabletHarness.sessionStore.setFullscreenPane(PaneKey(m1.id, 'ps1'));
          expect(tabletOpenedSubs, isEmpty);

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: KeyedSubtree(
                key: const ValueKey<String>('fresh_tablet_mount'),
                child: FeedShellScreen(
                  sessionStore: tabletHarness.sessionStore,
                  machineController: tabletHarness.machineController,
                  paneStreamCoordinator: tabletCoord,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tabletHarness.sessionStore.fullscreenPaneKey, isNull);
          expect(tabletHarness.sessionStore.dualRightPaneKey, isNull);
          expect(
            tabletHarness.sessionStore.focusedDetailPaneKey,
            PaneKey(m1.id, 'ps2'),
          );
          expect(tabletOpenedSubs, equals(['ps2']));
          expect(ps1ReadCount, 0);
          expect(find.textContaining('ps2 dual output'), findsOneWidget);

          // Wide outgoing pane guard: even with `ps1` in expandedPaneKeys from Portrait,
          // switching Tablet detail focus `ps1 -> ps2` before `ps1` read returns `not_found` -> NO tombstone!
          tabletHarness.sessionStore.expandPane(PaneKey(m1.id, 'ps1'));
          final wideSwitchGate = Completer<PaneReadResult>();
          ps1ReadGate = wideSwitchGate;
          tabletHarness.sessionStore.setFocusedDetailPane(
            PaneKey(m1.id, 'ps1'),
          );
          await tester.pumpAndSettle();
          expect(ps1ReadGate, isNull);
          tabletHarness.sessionStore.setFocusedDetailPane(
            PaneKey(m1.id, 'ps2'),
          );
          wideSwitchGate.completeError(
            const HerdrRpcError(code: 'not_found', message: 'gone'),
          );
          await tester.pumpAndSettle();
          expect(tabletHarness.sessionStore.closedPaneTombstones, isEmpty);

          // Enter SPLIT 2, then tombstone dual right pane `ps1` -> FeedTombstoneStage renders (never stale snapshot!):
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          expect(find.textContaining('ps1 dual output'), findsOneWidget);
          tabletHarness.sessionStore.markPaneClosed(PaneKey(m1.id, 'ps1'));
          await tester.pumpAndSettle();
          expect(find.byType(FeedTombstoneStage), findsOneWidget);

          // Fold right tombstone, rotate Tablet -> empty Portrait list -> Tablet closes pending subscription cleanly,
          // then back to Tablet & disconnect `m1` -> SPLIT 2 disabled for offline left pane!
          await tester.tap(find.text('DISMISS'));
          await tester.pumpAndSettle();
          tabletHarness.sessionStore.foldPane(PaneKey(m1.id, 'ps1'));
          expect(
            tabletCoord.slotStateFor(PaneKey(m1.id, 'ps2')).phase,
            PaneStreamPhase.pendingAck,
          );
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(
            tabletCoord.slotStateFor(PaneKey(m1.id, 'ps2')).phase,
            PaneStreamPhase.inactive,
          );
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          tabletHarness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.disconnected,
              connectionGeneration: 1,
            ),
          );
          await tester.pumpAndSettle();
          final splitDisabled = tester.widget<HerdrDisabledButton>(
            find.ancestor(
              of: find.text('SPLIT 2'),
              matching: find.byType(HerdrDisabledButton),
            ),
          );
          expect(splitDisabled.label, 'SPLIT 2');

          // 6b. Portrait Fullscreen (ps1, NOT pre-expanded) -> wide (Tablet) -> Portrait with pending ReadPaneOutput:
          //     pending fetch survives rotation without restarting AND fullscreen restores ps1 on return!
          final rotationHarness = _FeedTestHarness(
            machines: [m1],
            pins: [m1Pin],
          );
          addTearDown(rotationHarness.dispose);
          await rotationHarness.initialize();
          final rotCoord = PaneStreamCoordinator(
            sessionStore: rotationHarness.sessionStore,
            transportPool: rotationHarness.pool,
          );
          addTearDown(rotCoord.dispose);
          var rotPs1Count = 0;
          final rotPs1Gate = Completer<PaneReadResult>();
          final prevRotHandler = rotationHarness.gateway.onCommand;
          rotationHarness.gateway.onCommand = (cmd, gw) {
            if (cmd is OpenPaneSubscription) {
              final gen =
                  rotationHarness.sessionStore
                      .stateFor(cmd.machineId)
                      ?.connectionGeneration ??
                  1;
              gw.emit(
                PaneSubscriptionOpenResult(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  connectionGeneration: gen,
                  streamGeneration: cmd.streamGeneration,
                ),
              );
              return;
            }
            if (cmd is ReadPaneOutput && cmd.paneId == 'ps1') {
              rotPs1Count++;
              unawaited(
                rotPs1Gate.future.then(
                  (res) => gw.emit(
                    PaneReadResponse(
                      callId: cmd.callId,
                      machineId: cmd.machineId,
                      result: res,
                    ),
                  ),
                ),
              );
              return;
            }
            if (cmd is ReadPaneOutput) {
              gw.emit(
                PaneReadResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  result: const PaneReadResult(
                    paneId: 'ps2',
                    workspaceId: 'ws-s1',
                    tabId: 'ts1',
                    source: ReadSource.recentUnwrapped,
                    format: ReadFormat.text,
                    text: 'ps2 ready',
                    revision: 100,
                    truncated: false,
                  ),
                ),
              );
              return;
            }
            prevRotHandler?.call(cmd, gw);
          };
          await _setViewport(tester, const Size(390, 780));
          await rotationHarness.syncMachineLive(m1.id, dualShellsSnap);
          rotationHarness.sessionStore.openFullscreenPane(
            PaneKey(m1.id, 'ps1'),
          );
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: KeyedSubtree(
                key: const ValueKey<String>('fresh_portrait_rotation'),
                child: FeedShellScreen(
                  sessionStore: rotationHarness.sessionStore,
                  machineController: rotationHarness.machineController,
                  paneStreamCoordinator: rotCoord,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(rotPs1Count, 1);

          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          expect(rotPs1Count, 1);
          expect(rotationHarness.sessionStore.fullscreenPaneKey, isNull);

          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(rotPs1Count, 1);
          expect(
            rotationHarness.sessionStore.fullscreenPaneKey,
            PaneKey(m1.id, 'ps1'),
          );
          expect(rotationHarness.sessionStore.closedPaneTombstones, isEmpty);

          rotPs1Gate.complete(
            const PaneReadResult(
              paneId: 'ps1',
              workspaceId: 'ws-s1',
              tabId: 'ts1',
              source: ReadSource.recentUnwrapped,
              format: ReadFormat.text,
              text: 'ps1 fullscreen fetch survived rotation',
              revision: 100,
              truncated: false,
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.textContaining('ps1 fullscreen fetch survived rotation'),
            findsOneWidget,
          );
          expect(find.textContaining('1/2'), findsOneWidget);

          // 6c. Fullscreen arrows skip tombstoned closed pane (`ps2`) -> `1/2` shrinks to `1/1`:
          rotationHarness.sessionStore.expandPane(PaneKey(m1.id, 'ps2'));
          rotationHarness.sessionStore.markPaneClosed(PaneKey(m1.id, 'ps2'));
          await tester.pumpAndSettle();
          expect(find.textContaining('1/1'), findsOneWidget);

          // 6d. Agent fullscreen -> Tablet filter exclusion (`BLK` drops stale pending read guard without tombstone),
          //     and demote-to-Shell while another agent remains + tapping `BLK` preserves Portrait `‹ SHELLS` restore!
          final demoteSnap = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [
              _ws(
                id: 'ws-d1',
                number: 1,
                label: 'api',
                status: AgentStatus.working,
                paneCount: 2,
              ),
            ],
            tabs: [
              _tab(id: 'td1', wsId: 'ws-d1', number: 1, label: 'claude'),
              _tab(id: 'td2', wsId: 'ws-d1', number: 2, label: 'codex'),
            ],
            panes: [
              _pane(
                id: 'pd1',
                wsId: 'ws-d1',
                tabId: 'td1',
                label: 'claude',
                status: AgentStatus.working,
              ),
              _pane(
                id: 'pd2',
                wsId: 'ws-d1',
                tabId: 'td2',
                label: 'codex',
                status: AgentStatus.working,
              ),
            ],
            layouts: const [],
            agents: [
              _agent(
                paneId: 'pd1',
                wsId: 'ws-d1',
                tabId: 'td1',
                name: 'claude',
                status: AgentStatus.working,
              ),
              _agent(
                paneId: 'pd2',
                wsId: 'ws-d1',
                tabId: 'td2',
                name: 'codex',
                status: AgentStatus.working,
              ),
            ],
            focusedWorkspaceId: 'ws-d1',
            focusedTabId: 'td1',
            focusedPaneId: 'pd1',
          );
          var pd1ReadCount = 0;
          var pd2ReadCount = 0;
          var verifySnapshotCount = 0;
          Completer<SessionSnapshot>? holdVerifySnapshotGate;
          Completer<void>? holdPd2OpenGate;
          Completer<PaneReadResult>? pd2ReadGate;
          var failPd2SubNotFound = false;
          final prevDemoteHandler = rotationHarness.gateway.onCommand;
          rotationHarness.gateway.onCommand = (cmd, gw) {
            if (cmd is OpenPaneSubscription &&
                !failPd2SubNotFound &&
                holdPd2OpenGate != null) {
              final subPaneId =
                  (cmd.subscriptions.first.toJson()['pane_id'] as String?) ??
                  '';
              if (subPaneId == 'pd2') {
                final openGate = holdPd2OpenGate!;
                holdPd2OpenGate = null;
                final gen =
                    rotationHarness.sessionStore
                        .stateFor(cmd.machineId)
                        ?.connectionGeneration ??
                    2;
                unawaited(
                  openGate.future.then(
                    (_) => gw.emit(
                      PaneSubscriptionOpenResult(
                        callId: cmd.callId,
                        machineId: cmd.machineId,
                        connectionGeneration: gen,
                        streamGeneration: cmd.streamGeneration,
                      ),
                    ),
                  ),
                );
                return;
              }
            }
            if (cmd is FetchSessionSnapshot && holdVerifySnapshotGate != null) {
              verifySnapshotCount++;
              final snapGate = holdVerifySnapshotGate!;
              holdVerifySnapshotGate = null;
              unawaited(
                snapGate.future.then(
                  (snap) => gw.emit(
                    SessionSnapshotResponse(
                      callId: cmd.callId,
                      machineId: cmd.machineId,
                      snapshot: snap,
                    ),
                  ),
                ),
              );
              return;
            }
            if (cmd is OpenPaneSubscription && failPd2SubNotFound) {
              final subPaneId =
                  (cmd.subscriptions.first.toJson()['pane_id'] as String?) ??
                  '';
              if (subPaneId == 'pd2') {
                final gen =
                    rotationHarness.sessionStore
                        .stateFor(cmd.machineId)
                        ?.connectionGeneration ??
                    2;
                gw.emit(
                  PaneSubscriptionOpenResult(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    connectionGeneration: gen,
                    streamGeneration: cmd.streamGeneration,
                  ),
                );
                unawaited(
                  Future<void>.delayed(
                    Duration.zero,
                    () => gw.emit(
                      PaneSubscriptionEventNotification(
                        PaneSubscriptionError(
                          machineId: cmd.machineId,
                          connectionGeneration: gen,
                          streamGeneration: cmd.streamGeneration,
                          error: const HerdrRpcError(
                            code: 'not_found',
                            message: 'missing',
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                return;
              }
            }
            if (cmd is ReadPaneOutput && cmd.paneId == 'pd1') {
              pd1ReadCount++;
            }
            if (cmd is ReadPaneOutput && cmd.paneId == 'pd2') {
              pd2ReadCount++;
              final gate = pd2ReadGate;
              if (gate != null && !gate.isCompleted) {
                pd2ReadGate = null;
                unawaited(
                  gate.future.then(
                    (res) => gw.emit(
                      PaneReadResponse(
                        callId: cmd.callId,
                        machineId: cmd.machineId,
                        result: res,
                      ),
                    ),
                    onError: (Object err) => gw.emit(
                      PaneReadResponse(
                        callId: cmd.callId,
                        machineId: cmd.machineId,
                        rpcError: err is HerdrRpcError ? err : null,
                      ),
                    ),
                  ),
                );
                return;
              }
            }
            prevDemoteHandler?.call(cmd, gw);
          };
          await rotationHarness.syncMachineLive(m1.id, demoteSnap);
          rotationHarness.sessionStore.setScopedWorkspace(
            WorkspaceKey(m1.id, 'ws-d1'),
          );
          rotationHarness.sessionStore.openFullscreenPane(
            PaneKey(m1.id, 'pd1'),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);

          // Working agent `pd2` pending read + coordinator pre-ACK `not_found` in Tablet, then tap `BLK` ->
          // closes `pd2` slot cleanly AND pre-frame `not_found` does NOT tombstone `pd2`:
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          final tabletVerifySnapGate = Completer<SessionSnapshot>();
          holdVerifySnapshotGate = tabletVerifySnapGate;
          final filterExcludeGate = Completer<PaneReadResult>();
          pd2ReadGate = filterExcludeGate;
          failPd2SubNotFound = true;
          await tester.tap(find.text('codex').first);
          await tester.pumpAndSettle();
          expect(pd2ReadGate, isNull);
          expect(verifySnapshotCount, 1);
          expect(
            rotCoord.slotStateFor(PaneKey(m1.id, 'pd2')).isDegraded,
            isTrue,
          );
          final pd2ReadsBeforeBlkTablet = pd2ReadCount;
          await tester.tap(find.textContaining('BLK ('));
          expect(rotationHarness.sessionStore.focusedDetailPaneKey, isNull);
          filterExcludeGate.completeError(
            const HerdrRpcError(code: 'not_found', message: 'gone'),
          );
          tabletVerifySnapGate.complete(demoteSnap);
          await tester.pumpAndSettle();
          expect(pd2ReadCount, pd2ReadsBeforeBlkTablet);
          expect(
            rotCoord.slotStateFor(PaneKey(m1.id, 'pd2')).phase,
            PaneStreamPhase.inactive,
          );
          expect(
            rotationHarness.sessionStore.closedPaneTombstones.containsKey(
              PaneKey(m1.id, 'pd2'),
            ),
            isFalse,
          );
          failPd2SubNotFound = false;
          await tester.tap(find.textContaining('ALL ('));
          await tester.pumpAndSettle();

          // Portrait expanded RUN accordion `pd2` pre-ACK `not_found` while tapping `BLK` -> NO tombstone:
          await _setViewport(tester, const Size(390, 780));
          rotationHarness.sessionStore.setFullscreenPane(null);
          await tester.pumpAndSettle();
          final portraitVerifySnapGate = Completer<SessionSnapshot>();
          holdVerifySnapshotGate = portraitVerifySnapGate;
          final portraitFilterGate = Completer<PaneReadResult>();
          pd2ReadGate = portraitFilterGate;
          failPd2SubNotFound = true;
          rotationHarness.sessionStore.expandPane(PaneKey(m1.id, 'pd2'));
          await tester.pumpAndSettle();
          expect(verifySnapshotCount, 2);
          expect(
            rotCoord.slotStateFor(PaneKey(m1.id, 'pd2')).isDegraded,
            isTrue,
          );
          final pd2ReadsBeforeBlkPortrait = pd2ReadCount;
          await tester.tap(find.textContaining('BLK ('));
          portraitFilterGate.completeError(
            const HerdrRpcError(code: 'not_found', message: 'gone'),
          );
          portraitVerifySnapGate.complete(demoteSnap);
          await tester.pumpAndSettle();
          expect(pd2ReadCount, pd2ReadsBeforeBlkPortrait);
          expect(
            rotCoord.slotStateFor(PaneKey(m1.id, 'pd2')).phase,
            PaneStreamPhase.inactive,
          );
          expect(
            rotationHarness.sessionStore.closedPaneTombstones.containsKey(
              PaneKey(m1.id, 'pd2'),
            ),
            isFalse,
          );
          failPd2SubNotFound = false;
          rotationHarness.sessionStore.foldPane(PaneKey(m1.id, 'pd2'));
          await tester.tap(find.textContaining('ALL ('));
          await tester.pumpAndSettle();

          // Opening `pd1` Fullscreen then immediately returning to list before snapshot settles
          // permanently invalidates `pd2`'s old verifier token (no revived `pane.read` or tombstone):
          final fsVerifySnapGate = Completer<SessionSnapshot>();
          holdVerifySnapshotGate = fsVerifySnapGate;
          pd2ReadGate = null;
          failPd2SubNotFound = true;
          rotationHarness.sessionStore.expandPane(PaneKey(m1.id, 'pd2'));
          await tester.pumpAndSettle();
          expect(verifySnapshotCount, 3);
          final pd2ReadsBeforeFs = pd2ReadCount;
          failPd2SubNotFound = false;
          rotationHarness.sessionStore.openFullscreenPane(
            PaneKey(m1.id, 'pd1'),
          );
          rotationHarness.sessionStore.setFullscreenPane(null);
          fsVerifySnapGate.complete(demoteSnap);
          await tester.pumpAndSettle();
          expect(pd2ReadCount, pd2ReadsBeforeFs);
          expect(
            rotationHarness.sessionStore.closedPaneTombstones.containsKey(
              PaneKey(m1.id, 'pd2'),
            ),
            isFalse,
          );
          rotationHarness.sessionStore.foldPane(PaneKey(m1.id, 'pd2'));
          await tester.pumpAndSettle();

          // Pausing and resuming on the same connectionGeneration advances `_reconcileEpoch` and rejects
          // pre-pause verifiers BEFORE any replacement slot or attempt token bump lands:
          final pauseVerifySnapGate = Completer<SessionSnapshot>();
          holdVerifySnapshotGate = pauseVerifySnapGate;
          failPd2SubNotFound = true;
          rotationHarness.sessionStore.expandPane(PaneKey(m1.id, 'pd2'));
          await tester.pumpAndSettle();
          expect(verifySnapshotCount, 4);
          final pd2ReadsBeforePause = pd2ReadCount;
          final replacementOpenGate = Completer<void>();
          holdPd2OpenGate = replacementOpenGate;
          failPd2SubNotFound = false;
          rotCoord.setLifecyclePaused(true);
          rotCoord.setLifecyclePaused(false);
          pauseVerifySnapGate.complete(demoteSnap);
          await tester.pumpAndSettle();
          expect(pd2ReadCount, pd2ReadsBeforePause);
          expect(
            rotationHarness.sessionStore.closedPaneTombstones.containsKey(
              PaneKey(m1.id, 'pd2'),
            ),
            isFalse,
          );
          replacementOpenGate.complete();
          await tester.pumpAndSettle();
          expect(
            rotCoord.slotStateFor(PaneKey(m1.id, 'pd2')).phase,
            PaneStreamPhase.pendingAck,
          );
          rotationHarness.sessionStore.foldPane(PaneKey(m1.id, 'pd2'));
          await tester.pumpAndSettle();

          // Rotate working agent `pd1` fullscreen ALL -> Tablet, change filter ALL -> RUN while pd1 matches ->
          // rotating back to Portrait STILL restores pd1 fullscreen!
          await _setViewport(tester, const Size(390, 780));
          rotationHarness.sessionStore.openFullscreenPane(
            PaneKey(m1.id, 'pd1'),
          );
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          await tester.tap(find.textContaining('RUN ('));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(
            rotationHarness.sessionStore.fullscreenPaneKey,
            PaneKey(m1.id, 'pd1'),
          );

          // Rotate to Tablet, quickly toggle BLK -> RUN before next build -> 2s polling on `pd1` resumes cleanly:
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          final readsBeforeQuickToggle = pd1ReadCount;
          await tester.tap(find.textContaining('BLK ('));
          await tester.tap(find.textContaining('RUN ('));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
          expect(pd1ReadCount, greaterThan(readsBeforeQuickToggle));
          await _setViewport(tester, const Size(390, 780));
          rotationHarness.sessionStore.openFullscreenPane(
            PaneKey(m1.id, 'pd1'),
          );
          await tester.pumpAndSettle();

          // Rotate to Tablet, demote pd1 to Shell while pd2 remains, tap `BLK`, then rotate back to Portrait ->
          // STILL restores pd1 under `‹ SHELLS`!
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          rotationHarness.gateway.emit(
            EventReceived(
              machineId: m1.id,
              connectionGeneration: 2,
              envelope: const EventEnvelope(
                event: EventKind.paneAgentDetected,
                data: PaneAgentDetectedEvent(
                  paneId: 'pd1',
                  workspaceId: 'ws-d1',
                  released: true,
                  finalStatus: AgentStatus.idle,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.textContaining('BLK ('));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(
            rotationHarness.sessionStore.fullscreenPaneKey,
            PaneKey(m1.id, 'pd1'),
          );
          expect(
            rotationHarness.sessionStore.activeEntityView,
            FeedEntityView.shells,
          );

          // Retained tombstone in Tablet + tap `BLK` still preserves Portrait Fullscreen tombstone restore!
          rotationHarness.sessionStore.openFullscreenPane(
            PaneKey(m1.id, 'pd2'),
          );
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          rotationHarness.sessionStore.markPaneClosed(PaneKey(m1.id, 'pd2'));
          await tester.pumpAndSettle();
          await tester.tap(find.textContaining('BLK ('));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(find.byType(FeedTombstoneAccordion), findsOneWidget);
          expect(
            rotationHarness.sessionStore.fullscreenPaneKey,
            PaneKey(m1.id, 'pd2'),
          );
        },
      );

      testWidgets(
        'NAV-P6 Acceptance: framed cards, 2-slot headers, stale idl row, 3-tier heights, scoped copy, non-actionable multi-host 0-WS, enabled switcher RESYNC, AUTH STORAGE BLOCKED',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
          final pwMachine = MachineProfile(
            id: _m1.id,
            name: _m1.name,
            host: _m1.host,
            port: 22,
            username: 'alexis',
            authMode: AuthMode.password,
            rememberPassword: true,
            sessionName: 'default',
            autoConnect: false,
            createdAt: DateTime.utc(2026, 11, 24),
          );
          final pwM2 = MachineProfile(
            id: _m2.id,
            name: _m2.name,
            host: _m2.host,
            port: 22,
            username: 'alexis',
            authMode: AuthMode.password,
            rememberPassword: true,
            autoConnect: false,
            createdAt: DateTime.utc(2026, 11, 24),
          );
          final harness = _FeedTestHarness(machines: [pwMachine, pwM2]);
          addTearDown(harness.dispose);
          await harness.initialize();

          final snapM1 = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            focusedWorkspaceId: 'ws-1',
            focusedTabId: 'tab-1',
            focusedPaneId: 'pane-1',
            workspaces: [
              ..._sampleM1Snapshot().workspaces,
              _ws(
                id: 'ws-3',
                number: 3,
                label: 'scratch',
                activeTabId: 'tab-3',
                status: AgentStatus.idle,
              ),
            ],
            tabs: [
              ..._sampleM1Snapshot().tabs,
              _tab(
                id: 'tab-3',
                wsId: 'ws-3',
                number: 1,
                label: 'notes',
                paneCount: 1,
              ),
            ],
            panes: [
              ..._sampleM1Snapshot().panes,
              _pane(
                id: 'pane-6',
                wsId: 'ws-3',
                tabId: 'tab-3',
                label: 'claude-notes',
                status: AgentStatus.idle,
                revision: 99,
              ),
            ],
            layouts: const [],
            agents: [
              ..._sampleM1Snapshot().agents,
              _agent(
                paneId: 'pane-6',
                wsId: 'ws-3',
                tabId: 'tab-3',
                name: 'claude-notes',
                status: AgentStatus.idle,
              ),
            ],
          );
          await harness.syncMachineLive(pwMachine.id, snapM1);
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
          harness.emitTransportPhase(
            _m2.id,
            ConnectionPhase.disconnected,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.timeout,
              message: 'offline',
              isRetryable: true,
            ),
          );

          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // Framed HerdrWorkspaceGroup + 2-slot 36dp HerdrWorkspaceHeader without ⋮ or header STALE chip;
          // stale agent row keeps STALE chip + ▾, zero DIAG/READ strings anywhere.
          expect(find.byType(HerdrWorkspaceGroup), findsNWidgets(4));
          for (final element in find.byType(HerdrWorkspaceHeader).evaluate()) {
            expect(element.size!.height, equals(36.0));
          }
          expect(
            find.descendant(
              of: find.byType(HerdrWorkspaceHeader),
              matching: find.text('STALE'),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(HerdrAgentRow),
              matching: find.text('STALE'),
            ),
            findsOneWidget,
          );
          expect(byHerdrIcon(HerdrIconName.moreVert), findsNothing);
          expect(find.textContaining('DIAG'), findsNothing);
          expect(find.text('READ'), findsNothing);
          expect(find.text('READ ›'), findsNothing);

          // Scope to pwMachine, then check all 3 workspace telemetry strings & heights in Portrait and Landscape.
          harness.sessionStore.setHostScope(pwMachine.id);
          await tester.pumpAndSettle();

          await _scopeWsViaUi(tester, '1:api');
          await tester.pumpAndSettle();
          expect(
            find.text('herdr-api · linked worktree (herdr-api-nav)'),
            findsOneWidget,
          );
          expect(
            tester.getSize(find.byType(HerdrTelemetryBar).first).height,
            equals(32.0),
          );

          await _scopeWsViaUi(tester, '2:mobile');
          await tester.pumpAndSettle();
          expect(find.text('herdr-anywhere · main checkout'), findsOneWidget);

          await _scopeWsViaUi(tester, '3:scratch');
          expect(find.text('#3 scratch'), findsOneWidget);

          // Landscape 844x390 telemetry bar (26dp), filter strip (32dp), workspace header (32dp) & LAND-TERM-FULL without ⤡.
          await _scopeWsViaUi(tester, '1:api');
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byType(HerdrTelemetryBar).first).height,
            equals(26.0),
          );
          harness.sessionStore.setScopedWorkspace(null);
          await tester.pumpAndSettle();
          expect(
            tester.getSize(find.byType(HerdrWorkspaceHeader).first).height,
            equals(32.0),
          );

          // Portrait 390x780 inline accordion (40dp, tap header collapses, borderless
          // `open-in-full`) + Fullscreen switcher pinned at the bottom (no `⤡`).
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          await tester.tap(find.text('claude-1'));
          await tester.pumpAndSettle();
          expect(
            tester.getSize(find.byType(FeedAccordionHeader).first).height,
            equals(40.0),
          );
          expect(
            find.descendant(
              of: find.byType(FeedAccordionHeader),
              matching: find.text('BLK'),
            ),
            findsNothing,
          );
          expect(byHerdrIcon(HerdrIconName.openInFull), findsOneWidget);
          await tester.tap(byHerdrIcon(HerdrIconName.openInFull));
          await tester.pumpAndSettle();
          expect(find.text('⤡'), findsNothing);
          expect(find.byType(FeedAgentSwitcher), findsOneWidget);
          final switcherRect = tester.getRect(find.byType(FeedAgentSwitcher));
          expect(switcherRect.height, equals(40.0));
          expect(
            switcherRect.bottom,
            equals(tester.getRect(find.byType(HerdrScaffold)).bottom),
          );
          final prevHalf = tester.getRect(
            find.byKey(const ValueKey<String>('feed_agent_switcher_previous')),
          );
          expect(prevHalf.top, greaterThanOrEqualTo(switcherRect.top));
          expect(prevHalf.bottom, lessThanOrEqualTo(switcherRect.bottom));

          // Landscape Fullscreen / Split at 844x390 has no ⤡ exit button.
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(find.text('⤡'), findsNothing);

          // Return to list in Portrait, then verify Portrait-Tablet 768x1024 uses 36dp workspace headers + 40dp topbar.
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(768, 1024));
          await tester.pumpAndSettle();
          expect(tester.getSize(find.byType(HerdrTopBar)).height, equals(40.0));
          expect(
            tester.getSize(find.byType(HerdrWorkspaceHeader).first).height,
            equals(36.0),
          );

          // Mid-session known_hosts block keeps connected RESYNC enabled in NAV-HOST-SWITCHER;
          // mid-session AUTH STORAGE BLOCKED surfaces global AUTH STORAGE BLOCKED + OPEN HOSTS banner.
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
          await harness.machineController.reloadStores();
          await tester.pumpAndSettle();

          final sentBeforeResync = harness.gateway.sentCommands.length;
          await _sendCtrlR(tester);
          expect(
            harness.gateway.sentCommands
                .skip(sentBeforeResync)
                .whereType<FetchSessionSnapshot>(),
            isNotEmpty,
          );

          await harness.kvStore.write(
            knownHostsStorageKey,
            _encodeKnownHosts(const []),
          );
          await harness.kvStore.write(credentialsStorageKey, '{corrupt');
          await harness.machineController.reloadStores();
          await tester.pumpAndSettle();
          expect(find.text('AUTH STORAGE BLOCKED'), findsOneWidget);
          expect(find.text('OPEN HOSTS'), findsWidgets);

          // Multi-host 0-workspace ALL HOSTS shared banner is non-actionable.
          final emptyHarness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(emptyHarness.dispose);
          await emptyHarness.initialize();
          emptyHarness.holdSnapshotMachines.addAll([_m1.id, _m2.id]);
          emptyHarness.emitConnectedSyncing(_m1.id);
          emptyHarness.emitConnectedSyncing(_m2.id);
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                key: const ValueKey<String>('empty-multi-host'),
                sessionStore: emptyHarness.sessionStore,
                machineController: emptyHarness.machineController,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('ALL HOSTS SYNCING'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(HerdrBanner),
              matching: find.text('DETAILS'),
            ),
            findsNothing,
          );
          expect(find.text('RESYNC'), findsNothing);
          expect(find.text('RETRY'), findsNothing);
        },
      );
    });
  }

  testWidgets(
    'NAV-P6 MyApp routes: single-mounted FeedShellScreen reuse, ?from=feed backLabel, and areAllConfiguredHostsBlockedByAuthStores gate',
    (tester) async {
      await _setViewport(tester, const Size(1024, 768));

      // 1) All configured hosts blocked by auth storage -> startup stays on /machines even after adding another profile via FORM-NEW.
      final blockedPw = MachineProfile(
        id: _m1.id,
        name: _m1.name,
        host: _m1.host,
        port: 22,
        username: 'alexis',
        authMode: AuthMode.password,
        rememberPassword: true,
        autoConnect: false,
        createdAt: DateTime.utc(2026, 11, 24),
      );
      final blockedHarness = MachineUiHarness(
        initialKv: {
          machinesStorageKey: _encodeMachines([blockedPw]),
          credentialsStorageKey: '{corrupt',
        },
      );
      addTearDown(blockedHarness.dispose);
      await tester.pumpWidget(
        MyApp(
          key: const ValueKey<String>('blocked-app'),
          machineRepository: blockedHarness.machineRepo,
          knownHostRepository: blockedHarness.knownHostRepo,
          transportPool: blockedHarness.pool,
          storeLock: blockedHarness.storeLock,
          now: blockedHarness.nowFn,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MachinesScreen), findsOneWidget);
      expect(find.byType(FeedShellScreen), findsNothing);

      // 2) Healthy configured hosts -> starts on /feed, preserves single FeedShellScreenState AND host scope across /machines ‹ FEED, Host Details FEED ›, and FORM-NEW SAVE & CONNECT.
      final healthyHarness = _FeedTestHarness(machines: [_m1, _m2]);
      addTearDown(healthyHarness.dispose);
      await tester.pumpWidget(
        MyApp(
          key: const ValueKey<String>('healthy-app'),
          machineRepository: healthyHarness.machineRepo,
          knownHostRepository: healthyHarness.knownHostRepo,
          transportPool: healthyHarness.pool,
          storeLock: healthyHarness.storeLock,
          now: healthyHarness.nowFn,
        ),
      );
      await tester.pumpAndSettle();
      await healthyHarness.syncMachineLive(_m1.id, _sampleM1Snapshot());
      await healthyHarness.syncMachineLive(_m2.id, _sampleM2Snapshot());
      await tester.pumpAndSettle();

      final feedFinder = find.byType(FeedShellScreen);
      expect(feedFinder, findsOneWidget);
      final initialFeedState = tester.state<State<FeedShellScreen>>(feedFinder);

      // Scope to _m2, push /machines via HOSTS, tap ‹ FEED -> keeps initialFeedState AND _m2 scope!
      await tester.tap(find.byType(HerdrPopoverButton).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(HerdrTopSheet),
          matching: find.text('linux-dev'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(HerdrPopoverButton).first,
          matching: find.text('linux-dev'),
        ),
        findsOneWidget,
      );
      expect(find.text('claude-1'), findsNothing);

      await _openHostsFromFeed(tester);
      await tester.pumpAndSettle();
      expect(find.byType(MachinesScreen), findsOneWidget);

      await tester.tap(find.byType(HerdrBackButton).first);
      await tester.pumpAndSettle();
      expect(feedFinder, findsOneWidget);
      expect(
        identical(
          tester.state<State<FeedShellScreen>>(feedFinder),
          initialFeedState,
        ),
        isTrue,
      );
      expect(
        find.descendant(
          of: find.byType(HerdrPopoverButton).first,
          matching: find.text('linux-dev'),
        ),
        findsOneWidget,
      );
      expect(find.text('claude-1'), findsNothing);

      // Push /machines, open _m1 Host Details, tap FEED › (default _openFeedForHost) -> reuses initialFeedState & scopes to _m1!
      await _openHostsFromFeed(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.text('mbp-m3'));
      await tester.pumpAndSettle();
      expect(find.byType(MachineDiagnosticsScreen), findsOneWidget);
      await tester.tap(find.text('OPEN FEED'));
      await tester.pumpAndSettle();
      expect(feedFinder, findsOneWidget);
      expect(
        identical(
          tester.state<State<FeedShellScreen>>(feedFinder),
          initialFeedState,
        ),
        isTrue,
      );
      expect(
        find.descendant(
          of: find.byType(HerdrPopoverButton).first,
          matching: find.text('mbp-m3'),
        ),
        findsOneWidget,
      );
      expect(find.text('claude-1'), findsWidgets);

      // Push /machines -> + ADD HOST -> FORM-NEW SAVE & CONNECT -> reuses initialFeedState & scopes to new host!
      await _openHostsFromFeed(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.text('+ ADD HOST'));
      await tester.pumpAndSettle();
      expect(find.byType(MachineFormScreen), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.widgetWithText(HerdrTextField, 'Display Name'),
          matching: find.byType(TextFormField),
        ),
        'gpu-node',
      );
      await tester.enterText(
        find.descendant(
          of: find.widgetWithText(HerdrTextField, 'Tailscale Host'),
          matching: find.byType(TextFormField),
        ),
        'gpu-node.tail91a.ts.net',
      );
      await tester.enterText(
        find.descendant(
          of: find.widgetWithText(HerdrTextField, 'SSH Username'),
          matching: find.byType(TextFormField),
        ),
        'alexis',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
      await tester.pumpAndSettle();
      expect(feedFinder, findsOneWidget);
      expect(
        identical(
          tester.state<State<FeedShellScreen>>(feedFinder),
          initialFeedState,
        ),
        isTrue,
      );
      expect(
        find.descendant(
          of: find.byType(HerdrPopoverButton).first,
          matching: find.text('gpu-node'),
        ),
        findsOneWidget,
      );

      // Simulate offline/error to tap FEED-STALE banner -> Host Details (?from=feed) shows ‹ FEED back label.
      healthyHarness.emitTransportPhase(
        _m1.id,
        ConnectionPhase.disconnected,
        error: const HerdrTransportError(
          kind: HerdrTransportErrorKind.timeout,
          message: 'offline',
          isRetryable: true,
        ),
      );
      await tester.pumpAndSettle();
      // Switch host scope back to mbp-m3 so FEED-STALE banner renders.
      await tester.tap(find.byType(HerdrPopoverButton).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(HerdrTopSheet),
          matching: find.text('mbp-m3'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('OFFLINE — STALE SNAPSHOT'));
      await tester.pumpAndSettle();
      expect(find.byType(MachineDiagnosticsScreen), findsOneWidget);
      expect(find.byType(HerdrBackButton), findsOneWidget);
    },
  );

  // NAV-P7 slice 3: one header, full-height sheets, NAV-AGENTS, SCOPE
  // WORKSPACE, NAV-TRIAGE, pull-to-refresh and Ctrl/Cmd+R, on every layout.
  const p7Sizes = <Size>[
    Size(390, 780),
    Size(768, 1024),
    Size(844, 390),
    Size(1024, 768),
  ];
  for (final brightness in Brightness.values) {
    for (final size in p7Sizes) {
      final tag =
          '${brightness.name} ${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('NAV-P7 header: one model, joined open tab ($tag)', (
        tester,
      ) async {
        await _setViewport(tester, size);
        final harness = _FeedTestHarness(machines: [_m1, _m2]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
        await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
        var hostsOpened = 0;
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
              onOpenHosts: () => hostsOpened++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // ALL HOSTS · AGENTS (n) · !N, no HOSTS cell, STREAMS chip, ribbon or caret.
        expect(find.byType(HerdrPopoverButton), findsNWidgets(3));
        expect(find.text('ALL HOSTS'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(HerdrTopBar),
            matching: find.text(
              'AGENTS (${harness.sessionStore.liveAgentsCount})',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.text('!${harness.sessionStore.liveBlockedCount}'),
          findsOneWidget,
        );
        expect(find.text('HOSTS'), findsNothing);
        expect(find.text('STREAMS'), findsNothing);
        expect(find.byType(HerdrBackButton), findsNothing);
        expect(find.textContaining('▾'), findsNothing);
        expect(
          tester.getSize(find.byType(HerdrTopBar)).height,
          size.height < 500 && size.width >= 600 ? 32 : 40,
        );

        // Hosts tab: the open tab is joined, footer is pinned, `×` is the only close.
        await tester.tap(find.byType(HerdrPopoverButton).first);
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsOneWidget);
        expect(
          tester
              .widgetList<HerdrPopoverButton>(find.byType(HerdrPopoverButton))
              .where((b) => b.open),
          hasLength(1),
        );
        expect(find.text('MANAGE HOSTS'), findsOneWidget);
        expect(find.text('SSH KEYS'), findsOneWidget);
        expect(find.text('+ ADD HOST'), findsOneWidget);
        expect(find.text('RESYNC'), findsNothing);
        expect(find.text('CLOSE'), findsNothing);
        final sheetBottom = tester.getRect(find.byType(HerdrTopSheet)).bottom;
        expect(
          tester.getRect(find.text('MANAGE HOSTS')).bottom,
          lessThanOrEqualTo(sheetBottom),
        );

        // Tapping another header cell pops this sheet first, then opens its own.
        await tester.tap(find.byType(HerdrPopoverButton).at(1));
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsOneWidget);
        expect(find.textContaining('AGENTS │'), findsOneWidget);
        expect(find.text('MANAGE HOSTS'), findsNothing);

        // At >= 600dp the area beside the width-limited sheet is inert.
        if (size.width >= 600) {
          await tester.tapAt(Offset(size.width - 8, size.height / 2));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
        }

        // `×` closes; the open tab's header cell closes too.
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsNothing);
        await tester.tap(find.byType(HerdrPopoverButton).last);
        await tester.pumpAndSettle();
        expect(find.textContaining('ATTENTION TRIAGE'), findsOneWidget);
        await tester.tap(find.byType(HerdrPopoverButton).last);
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsNothing);

        // Footer MANAGE HOSTS leaves the sheet and opens /machines.
        await _openHostsFromFeed(tester);
        expect(hostsOpened, 1);
      });

      testWidgets('NAV-P7 NAV-AGENTS row opens the agent ($tag)', (
        tester,
      ) async {
        await _setViewport(tester, size);
        final harness = _FeedTestHarness(machines: [_m1, _m2]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
        await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
        PaneKey? opened;
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
              onOpenAgent: (k) => opened = k,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(HerdrPopoverButton).at(1));
        await tester.pumpAndSettle();
        final n = harness.sessionStore.liveAgentsCount;
        expect(find.text('AGENTS │ $n LIVE'), findsOneWidget);
        expect(find.textContaining('BLOCKED ('), findsOneWidget);
        expect(find.textContaining('SHELLS ('), findsWidgets);
        final row = find
            .descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.byType(HerdrAgentRow),
            )
            .first;
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsNothing);
        if (resolveFeedLayoutMode(size) == FeedLayoutMode.singleColumn) {
          expect(opened, isNotNull);
        } else {
          expect(harness.sessionStore.focusedDetailPaneKey, isNotNull);
          expect(harness.sessionStore.activeEntityView, FeedEntityView.agents);
        }
      });

      testWidgets('NAV-P7 SCOPE WORKSPACE and the bar close ($tag)', (
        tester,
      ) async {
        await _setViewport(tester, size);
        final harness = _FeedTestHarness(machines: [_m1, _m2]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
        await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
        harness.sessionStore.setHostScope(_m1.id);
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _scopeWsViaUi(tester, '1:api');
        expect(
          harness.sessionStore.scopedWorkspaceKey,
          WorkspaceKey(_m1.id, 'ws-1'),
        );
        expect(find.byType(HerdrTelemetryBar), findsWidgets);

        // Footer is hidden when already scoped.
        await tester.tap(find.byType(HerdrTelemetryBar).first);
        await tester.pumpAndSettle();
        expect(find.textContaining('WORKSPACE #1'), findsOneWidget);
        expect(find.text('SCOPE WORKSPACE'), findsNothing);
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();

        // `×` restores the prior host scope.
        await tester.tap(
          find
              .descendant(
                of: find.byType(HerdrTelemetryBar),
                matching: find.byType(HerdrTopBarIconCell),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(harness.sessionStore.scopedWorkspaceKey, isNull);
        expect(harness.sessionStore.activeHostScope, _m1.id);
        expect(
          find.bySemanticsLabel(RegExp(r'^Workspace details for')),
          findsNothing,
        );
      });

      testWidgets('NAV-P7 NAV-TRIAGE rows and empty box ($tag)', (
        tester,
      ) async {
        await _setViewport(tester, size);
        final harness = _FeedTestHarness(machines: [_m1, _m3]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _emptySnapshot());
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Nothing blocked, nothing stale: empty box above MANAGE HOSTS, neutral title.
        await tester.tap(find.byType(HerdrPopoverButton).last);
        await tester.pumpAndSettle();
        expect(find.text('NOTHING NEEDS ATTENTION'), findsOneWidget);
        expect(find.text('MANAGE HOSTS'), findsOneWidget);
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();

        // m3 syncs, then loses its connection: one OFFLINE / STALE row, its
        // blocked Agents are not counted in !N.
        await harness.syncMachineLive(_m3.id, _sampleM3StaleSnapshot());
        await tester.pumpAndSettle();
        harness.gateway.emitState(
          MachineTransportState(
            machineId: _m3.id,
            connectionGeneration: 1,
            phase: ConnectionPhase.reconnecting,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(HerdrPopoverButton).last);
        await tester.pumpAndSettle();
        expect(find.text('OFFLINE / STALE (1)'), findsOneWidget);
        expect(find.text('NOTHING NEEDS ATTENTION'), findsNothing);
        expect(harness.sessionStore.liveBlockedCount, 0);
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();
      });

      testWidgets('NAV-P7 pull-to-refresh and Ctrl/Cmd+R resync ($tag)', (
        tester,
      ) async {
        await _setViewport(tester, size);
        final harness = _FeedTestHarness(machines: [_m1, _m2]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
        await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
            ),
          ),
        );
        await tester.pumpAndSettle();
        Iterable<String> fetched() => harness.gateway.sentCommands
            .whereType<FetchSessionSnapshot>()
            .map((c) => c.machineId);

        harness.gateway.sentCommands.clear();
        await tester.fling(
          find.byType(HerdrAgentRow).first,
          const Offset(0, 300),
          1000,
        );
        await tester.pumpAndSettle();
        expect(fetched().toSet(), {_m1.id, _m2.id});

        harness.gateway.sentCommands.clear();
        await _sendCtrlR(tester);
        expect(fetched().toSet(), {_m1.id, _m2.id});

        harness.gateway.sentCommands.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(fetched().toSet(), {_m1.id, _m2.id});
      });

      testWidgets('NAV-P7 fullscreen chrome: switcher, no swipe bar ($tag)', (
        tester,
      ) async {
        await _setViewport(tester, size);
        final harness = _FeedTestHarness(machines: [_m1]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
            ),
          ),
        );
        await tester.pumpAndSettle();
        harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-2'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final portrait =
            resolveFeedLayoutMode(size) == FeedLayoutMode.singleColumn;
        if (portrait) {
          // Bottom switcher, 40dp, pinned to the bottom edge, counter centred.
          final switcher = find.byType(FeedAgentSwitcher);
          expect(switcher, findsOneWidget);
          final rect = tester.getRect(switcher);
          expect(rect.height, 40.0);
          expect(rect.bottom, size.height);
          expect(rect.width, size.width);
          expect(find.textContaining('AGENT '), findsOneWidget);
          expect(
            tester
                .getCenter(
                  find.byKey(
                    const ValueKey<String>('feed_agent_switcher_counter'),
                  ),
                )
                .dx,
            closeTo(size.width / 2, 1.0),
          );
          // The retired Vue 2 header pieces stay gone.
          expect(find.text('RETURN TO FEED'), findsNothing);
          expect(find.text('RETURN TO FEED PREVIEW'), findsNothing);
          expect(find.byType(FeedAccordionHeader), findsNothing);
        }
        // `⋮` is not rendered while no terminal actions builder is wired.
        expect(byHerdrIcon(HerdrIconName.moreVert), findsNothing);

        // Closing the pane keeps the surface: a tombstone, no switcher, no button.
        harness.sessionStore.setFullscreenPane(null);
        await tester.pumpAndSettle();
        expect(find.byType(FeedAgentSwitcher), findsNothing);
      });

      Future<_FeedTestHarness> pumpP7Feed(
        WidgetTester tester, {
        PaneStreamCoordinator? coordinator,
        ValueNotifier<FeedShellIntent?>? intents,
      }) async {
        await _setViewport(tester, size);
        final harness = _FeedTestHarness(machines: [_m1]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
              paneStreamCoordinator: coordinator,
              intents: intents,
            ),
          ),
        );
        await tester.pumpAndSettle();
        return harness;
      }

      testWidgets(
        'NAV-P7 meta line LIVE / SYNCING / STALE, switcher wrap ($tag)',
        (tester) async {
          final harness = await pumpP7Feed(tester);
          final key = PaneKey(_m1.id, 'pane-1');
          final mode = resolveFeedLayoutMode(size);
          if (mode == FeedLayoutMode.singleColumn) {
            harness.sessionStore.openFullscreenPane(key);
          } else if (mode == FeedLayoutMode.landscapeSplit) {
            // LAND-TERM-FULL carries the same meta line.
            await tester.tap(
              find.bySemanticsLabel('Expand terminal full width'),
            );
          } else {
            return;
          }
          await tester.pumpAndSettle();
          expect(find.text('· LIVE'), findsOneWidget);

          // A connected host resyncing says SYNCING…, never STALE.
          harness.holdSnapshotMachines.add(_m1.id);
          harness.emitConnectedSyncing(_m1.id);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            harness.sessionStore.stateFor(_m1.id)!.syncPhase,
            SessionSyncPhase.syncing,
          );
          expect(find.text('· SYNCING…'), findsOneWidget);
          expect(find.text('· STALE'), findsNothing);

          // A disconnected host is STALE.
          harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
          await tester.pumpAndSettle();
          expect(find.text('· STALE'), findsOneWidget);
          expect(find.text('· LIVE'), findsNothing);
        },
      );

      testWidgets(
        'NAV-P7 switcher wraps N to 1 and the counter opens the list ($tag)',
        (tester) async {
          final harness = await pumpP7Feed(tester);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
          await tester.pumpAndSettle();
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final total = harness.sessionStore.liveAgentsCount;
          expect(find.text('AGENT 1/$total'), findsOneWidget);
          for (var i = 0; i < total; i++) {
            await tester.tap(
              find.byKey(const ValueKey<String>('feed_agent_switcher_next')),
            );
            await tester.pumpAndSettle();
          }
          expect(find.text('AGENT 1/$total'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_counter')),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          expect(find.text('AGENTS ($total)'), findsWidgets);
        },
      );

      testWidgets('NAV-P7 TERM-PANE-CLOSED: no switcher, no button ($tag)', (
        tester,
      ) async {
        final harness = await pumpP7Feed(tester);
        final key = PaneKey(_m1.id, 'pane-2');
        harness.sessionStore.openFullscreenPane(key);
        await tester.pumpAndSettle();
        harness.sessionStore.markPaneClosed(key);
        harness.gateway.emit(
          EventReceived(
            machineId: _m1.id,
            connectionGeneration: harness.sessionStore
                .stateFor(_m1.id)!
                .connectionGeneration,
            envelope: const EventEnvelope(
              event: EventKind.paneClosed,
              data: PaneClosedEvent(paneId: 'pane-2', workspaceId: 'ws-1'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // The fullscreen tombstone is still the surface here.
        expect(harness.sessionStore.closedPaneTombstones[key], isNotNull);
        expect(find.text('PANE CLOSED ON HOST'), findsWidgets);
        expect(find.byType(FeedAgentSwitcher), findsNothing);
        expect(find.text('RETURN TO FEED'), findsNothing);
        if (resolveFeedLayoutMode(size) == FeedLayoutMode.singleColumn) {
          // `header: none`: the top bar is the header, no CLOSED bar, no button.
          expect(find.text('CLOSED'), findsNothing);
          expect(find.byType(FeedTombstoneAccordion), findsOneWidget);
        }
      });

      testWidgets(
        'NAV-P7 feed intents: open the Agent, or reset to FEED-STALE ($tag)',
        (tester) async {
          final intents = ValueNotifier<FeedShellIntent?>(null);
          addTearDown(intents.dispose);
          final harness = await pumpP7Feed(tester, intents: intents);
          final store = harness.sessionStore;
          final agent = store.liveBlockedAgents.firstWhere(
            (BlockedAgentItem b) => b.pane.paneId == 'pane-1',
          );

          store.setEntityView(FeedEntityView.shells);
          store.setAgentStatusFilter(AgentStatusFilter.blocked);
          await tester.pumpAndSettle();
          intents.value = FeedOpenAgentIntent(agent);
          await tester.pumpAndSettle();
          expect(intents.value, isNull);
          expect(store.activeEntityView, FeedEntityView.agents);
          expect(store.agentStatusFilter, AgentStatusFilter.all);
          final portrait =
              resolveFeedLayoutMode(size) == FeedLayoutMode.singleColumn;
          if (portrait) {
            expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-1'));
          } else {
            expect(store.focusedDetailPaneKey, PaneKey(_m1.id, 'pane-1'));
          }

          store.setEntityView(FeedEntityView.shells);
          store.setScopedWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          // A connected host is no stale row: the intent is ignored.
          intents.value = FeedViewStaleHostIntent(_m1.id);
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
          harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
          await tester.pumpAndSettle();
          intents.value = FeedViewStaleHostIntent(_m1.id);
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, isNull);
          expect(store.activeEntityView, FeedEntityView.agents);
          expect(store.activeHostScope, _m1.id);
          expect(store.expandedPaneKeys, isEmpty);
        },
      );

      testWidgets(
        'NAV-P7 sheet header follows rotation, sheets pull with edge limits ($tag)',
        (tester) async {
          final harness = await pumpP7Feed(tester);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).last);
          await tester.pumpAndSettle();
          bool landscapeSize(Size z) => z.width >= 600 && z.height < 500;
          double overlayBar() =>
              tester.getSize(find.byType(HerdrTopBar).last).height;
          expect(overlayBar(), landscapeSize(size) ? 32.0 : 40.0);
          final rotated = Size(size.height, size.width);
          await _setViewport(tester, rotated);
          await tester.pumpAndSettle();
          expect(overlayBar(), landscapeSize(rotated) ? 32.0 : 40.0);
          expect(
            tester.getTopLeft(find.byType(HerdrTopSheet)).dy,
            overlayBar(),
          );
          // Platform scroll physics under the always-scrollable parent.
          final scrollable = tester.state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          // A real platform physics chain (edge limits / spring-back).
          final chain = <ScrollPhysics>[];
          for (
            ScrollPhysics? q = scrollable.position.physics;
            q != null;
            q = q.parent
          ) {
            chain.add(q);
          }
          expect(
            chain.any(
              (q) => q is ClampingScrollPhysics || q is BouncingScrollPhysics,
            ),
            isTrue,
          );
        },
      );

      testWidgets(
        'NAV-P7 empty live feed keeps RESYNC and HOSTS on a squeezed viewport ($tag)',
        (tester) async {
          await _setViewport(tester, Size(size.width, 100));
          final harness = _FeedTestHarness(machines: [_m1]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _emptySnapshot());
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          // Reachable by scrolling, never dropped.
          await tester.scrollUntilVisible(
            find.text('RESYNC'),
            80,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('RESYNC'), findsOneWidget);
          expect(find.text('HOSTS'), findsOneWidget);
        },
      );

      Future<_FeedTestHarness> pumpAcceptance(
        WidgetTester tester, {
        List<MachineProfile>? machines,
        Map<String, SessionSnapshot>? snapshots,
        bool pump = true,
      }) async {
        await _setViewport(tester, size);
        final list = machines ?? [_m1, _m2];
        final harness = _FeedTestHarness(machines: list);
        addTearDown(harness.dispose);
        await harness.initialize();
        final snaps =
            snapshots ??
            {_m1.id: _sampleM1Snapshot(), _m2.id: _sampleM2Snapshot()};
        for (final e in snaps.entries) {
          await harness.syncMachineLive(e.key, e.value);
        }
        if (pump) {
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
        }
        return harness;
      }

      testWidgets('NAV-P7 counts from the fixture and pinned footers ($tag)', (
        tester,
      ) async {
        final harness = await pumpAcceptance(tester);
        // Fixture: m1 has 4 Agents + 1 Shell, m2 has 1 Agent.
        expect(harness.sessionStore.liveAgentsCount, 5);
        final bar = find.byType(HerdrTopBar);
        expect(
          find.descendant(of: bar, matching: find.text('AGENTS (5)')),
          findsOneWidget,
        );
        expect(find.text('SHELLS (1)'), findsOneWidget);

        Future<void> expectFooterPinned() async {
          final footer = find.byType(HerdrFooterBar).last;
          expect(tester.getRect(footer).bottom, size.height);
          expect(
            tester.getRect(footer).width,
            size.width >= 600
                ? lessThanOrEqualTo(440.0)
                : closeTo(size.width, 0.5),
          );
        }

        // NAV-AGENTS: footer `SHELLS (1)` exactly once, in the footer.
        await tester.tap(find.byType(HerdrPopoverButton).at(1));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(HerdrFooterBar),
            matching: find.text('SHELLS (1)'),
          ),
          findsOneWidget,
        );
        await expectFooterPinned();
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();

        // NAV-HOST-SWITCHER and NAV-TRIAGE footers.
        await tester.tap(find.byType(HerdrPopoverButton).first);
        await tester.pumpAndSettle();
        await expectFooterPinned();
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();
        await tester.tap(find.byType(HerdrPopoverButton).last);
        await tester.pumpAndSettle();
        await expectFooterPinned();
        // Two blocked Agents in the fixture (pane-1, pane-m2-1).
        expect(find.text('ATTENTION TRIAGE │ 2 BLOCKED'), findsOneWidget);
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();
      });

      testWidgets('NAV-P7 NO LIVE AGENTS and NOTHING NEEDS ATTENTION ($tag)', (
        tester,
      ) async {
        final shellsOnly = SessionSnapshot(
          protocol: 22,
          version: '0.9.0',
          workspaces: [
            _ws(
              id: 'ws-s1',
              number: 1,
              label: 'sh',
              status: AgentStatus.idle,
              paneCount: 1,
            ),
          ],
          tabs: [_tab(id: 'ts1', wsId: 'ws-s1', number: 1, label: 'zsh')],
          panes: [_pane(id: 'ps1', wsId: 'ws-s1', tabId: 'ts1', label: 'zsh')],
          layouts: const [],
          agents: const [],
          focusedWorkspaceId: 'ws-s1',
          focusedTabId: 'ts1',
          focusedPaneId: 'ps1',
        );
        await pumpAcceptance(
          tester,
          machines: [_m1],
          snapshots: {_m1.id: shellsOnly},
        );
        await tester.tap(find.byType(HerdrPopoverButton).at(1));
        await tester.pumpAndSettle();
        expect(find.text('NO LIVE AGENTS'), findsOneWidget);
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();
        await tester.tap(find.byType(HerdrPopoverButton).last);
        await tester.pumpAndSettle();
        expect(find.text('NOTHING NEEDS ATTENTION'), findsOneWidget);
        // The title is danger only while blocked n > 0.
        final title = tester.widget<HerdrSectionHeader>(
          find.byType(HerdrSectionHeader).first,
        );
        expect(title.tone, HerdrTone.neutral);
        expect(find.text('ATTENTION TRIAGE │ 0 BLOCKED'), findsOneWidget);
      });

      testWidgets(
        'NAV-P7 triage title is danger while blocked, one row per stale host ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          await tester.tap(find.byType(HerdrPopoverButton).last);
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<HerdrSectionHeader>(
                  find.byType(HerdrSectionHeader).first,
                )
                .tone,
            HerdrTone.danger,
          );
          await tester.tap(_sheetClose());
          await tester.pumpAndSettle();
          // m2 drops: one OFFLINE / STALE row for the host with a snapshot.
          harness.emitTransportPhase(_m2.id, ConnectionPhase.disconnected);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).last);
          await tester.pumpAndSettle();
          expect(find.text('OFFLINE / STALE (1)'), findsOneWidget);
          expect(find.text('linux-dev'), findsWidgets);
        },
      );

      testWidgets('NAV-P7 FEED-SYNCING keeps the Agent count ($tag)', (
        tester,
      ) async {
        final harness = await pumpAcceptance(
          tester,
          machines: [_m1],
          snapshots: {_m1.id: _sampleM1Snapshot()},
        );
        expect(
          find.descendant(
            of: find.byType(HerdrTopBar),
            matching: find.text('AGENTS (4)'),
          ),
          findsOneWidget,
        );
        harness.holdSnapshotMachines.add(_m1.id);
        harness.emitConnectedSyncing(_m1.id);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          harness.sessionStore.stateFor(_m1.id)!.syncPhase,
          SessionSyncPhase.syncing,
        );
        // The retained cache stays counted in the top bar.
        expect(
          find.descendant(
            of: find.byType(HerdrTopBar),
            matching: find.text('AGENTS (4)'),
          ),
          findsOneWidget,
        );
      });

      testWidgets(
        'NAV-P7 NAV-AGENTS row opens the Agent, resets the filter ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final store = harness.sessionStore;
          // A matching filter must still be reset by a live row.
          store.setAgentStatusFilter(AgentStatusFilter.working);
          expect(store.agentStatusFilter, AgentStatusFilter.working);
          await tester.tap(find.byType(HerdrPopoverButton).at(1));
          await tester.pumpAndSettle();
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.text('claude-ui'),
                )
                .first,
          );
          await tester.pumpAndSettle();
          final key = PaneKey(_m1.id, 'pane-4');
          if (resolveFeedLayoutMode(size) == FeedLayoutMode.singleColumn) {
            expect(store.fullscreenPaneKey, key);
          } else {
            expect(store.focusedDetailPaneKey, key);
          }
          expect(store.activeEntityView, FeedEntityView.agents);
          expect(store.agentStatusFilter, AgentStatusFilter.all);
        },
      );

      testWidgets(
        'NAV-P7 pull-to-refresh: mixed scope resyncs live + syncError only ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(
            tester,
            machines: [_m1, _m2, _m3],
            snapshots: {_m1.id: _sampleM1Snapshot()},
          );
          // m2: connected, first sync fails -> syncError; m3 stays disconnected.
          harness.nextSnapshots.remove(_m2.id);
          harness.emitConnectedSyncing(_m2.id);
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.stateFor(_m2.id)!.syncPhase,
            SessionSyncPhase.syncError,
          );
          expect(harness.sessionStore.resyncEligibleMachineIds().toSet(), {
            _m1.id,
            _m2.id,
          });
          harness.nextSnapshots[_m2.id] = _sampleM2Snapshot();
          harness.gateway.sentCommands.clear();
          await tester.fling(
            find.byType(Scrollable).first,
            const Offset(0, 400),
            1000,
          );
          await tester.pumpAndSettle();
          final fetched = harness.gateway.sentCommands
              .whereType<FetchSessionSnapshot>()
              .map((c) => c.machineId)
              .toSet();
          expect(fetched, {_m1.id, _m2.id});
          expect(fetched, isNot(contains(_m3.id)));

          // The host switcher list pulls too.
          harness.gateway.sentCommands.clear();
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          await tester.fling(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.byType(Scrollable),
                )
                .first,
            const Offset(0, 400),
            1000,
          );
          await tester.pumpAndSettle();
          expect(
            harness.gateway.sentCommands
                .whereType<FetchSessionSnapshot>()
                .map((c) => c.machineId)
                .toSet(),
            {_m1.id, _m2.id},
          );
        },
      );

      testWidgets(
        'NAV-P7 SCOPE WORKSPACE restores the remembered host scope ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final store = harness.sessionStore;
          final ws = WorkspaceKey(_m1.id, 'ws-1');

          // From ALL HOSTS.
          store.scopeWorkspace(ws);
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, ws);
          store.clearWorkspaceScope();
          await tester.pumpAndSettle();
          expect(store.activeHostScope, isNull);

          // From the workspace's own host: kept.
          store.setHostScope(_m1.id);
          store.scopeWorkspace(ws);
          store.clearWorkspaceScope();
          expect(store.activeHostScope, _m1.id);

          // The remembered host is restored, not the workspace's own host.
          store.setHostScope(_m2.id);
          store.scopeWorkspace(ws);
          expect(store.activeHostScope, _m1.id);
          store.clearWorkspaceScope();
          expect(store.activeHostScope, _m2.id);

          // A reset clears the remembered scope: a later clear keeps the current one.
          store.setHostScope(null);
          store.scopeWorkspace(ws);
          store.setHostScope(_m2.id);
          expect(store.scopedWorkspaceKey, isNull);
          store.clearWorkspaceScope();
          expect(store.activeHostScope, _m2.id);
          await tester.pumpAndSettle();

          // The pinned footer is hidden once the workspace is the scope.
          store.setHostScope(null);
          await tester.pumpAndSettle();
          await _scopeWsViaUi(tester, '1:api');
          expect(store.scopedWorkspaceKey, ws);
          await tester.tap(
            find.bySemanticsLabel(RegExp(r'^Workspace details for')),
          );
          await tester.pumpAndSettle();
          expect(find.text('SCOPE WORKSPACE'), findsNothing);
        },
      );

      testWidgets(
        'NAV-P7 header per screen: no back at the root, joined open tab ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          expect(find.byType(HerdrBackButton), findsNothing);
          await tester.tap(find.byType(HerdrPopoverButton).at(1));
          await tester.pumpAndSettle();
          // The overlay header draws the open tab joined.
          final open = tester
              .widgetList<HerdrPopoverButton>(find.byType(HerdrPopoverButton))
              .where((b) => b.open);
          expect(open, isNotEmpty);
          await tester.tap(_sheetClose());
          await tester.pumpAndSettle();

          if (resolveFeedLayoutMode(size) == FeedLayoutMode.singleColumn) {
            harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
            await tester.pumpAndSettle();
            expect(find.byType(HerdrBackButton), findsOneWidget);
            final title = tester.getRect(find.byType(HerdrTerminalTitle));
            expect(title.center.dx, closeTo(size.width / 2, 1.0));
            await tester.tap(find.byType(HerdrPopoverButton).last);
            await tester.pumpAndSettle();
            expect(
              tester
                  .widgetList<HerdrPopoverButton>(
                    find.byType(HerdrPopoverButton),
                  )
                  .where((b) => b.open),
              isNotEmpty,
            );
          }
        },
      );

      testWidgets(
        'NAV-P7 NAV-AGENTS row replaces the TAB-DUAL-TERM right pane ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.tablet) {
            return;
          }
          final harness = await pumpAcceptance(tester);
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.dualRightPaneKey, isNotNull);
          harness.sessionStore.setAgentStatusFilter(AgentStatusFilter.blocked);
          await tester.tap(find.byType(HerdrPopoverButton).at(1));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text('codex-deploy'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.sessionStore.dualRightPaneKey,
            PaneKey(_m2.id, 'pane-m2-1'),
          );
          expect(harness.sessionStore.agentStatusFilter, AgentStatusFilter.all);
          expect(harness.sessionStore.activeEntityView, FeedEntityView.agents);
        },
      );

      testWidgets(
        'NAV-P7 a failing resync never escapes as an unhandled error ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          // The transport isolate is gone: resetSessionSyncBuffer throws.
          final previous = harness.gateway.onCommand;
          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ResetSessionSyncBuffer) throw StateError('isolate gone');
            previous?.call(cmd, gw);
          };
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump(const Duration(milliseconds: 50));
          expect(tester.takeException(), isNull);
          await harness.sessionStore.resyncScope();
        },
      );

      testWidgets(
        'NAV-P7 host-switcher row re-reads blocked storage at tap time ($tag)',
        (tester) async {
          await _setViewport(tester, size);
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
          var hostsOpened = 0;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () => hostsOpened++,
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          // Storage blocks after the sheet rendered, before the row is tapped.
          await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
          await harness.machineController.refreshKnownHostsOnly();
          await tester.pump();
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.text('linux-dev'),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(hostsOpened, 1);
          expect(harness.sessionStore.activeHostScope, isNull);
        },
      );

      testWidgets(
        'NAV-P7 choosing ALL HOSTS leaves host scope, own host keeps workspace scope ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final store = harness.sessionStore;
          store.setHostScope(_m1.id);
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.setAgentStatusFilter(AgentStatusFilter.blocked);
          await tester.pumpAndSettle();
          // Re-choosing the workspace's own host keeps the workspace scope.
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.text('mbp-m3'),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
          // ALL HOSTS resets the scope and the filter.
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.textContaining('All Live Hosts'),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(store.activeHostScope, isNull);
          expect(store.scopedWorkspaceKey, isNull);
          expect(store.agentStatusFilter, AgentStatusFilter.all);
        },
      );

      testWidgets(
        'NAV-P7 SCOPE WORKSPACE x: the current scope stays when the remembered host is gone ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final store = harness.sessionStore;
          store.setHostScope(_m2.id);
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          expect(store.activeHostScope, _m1.id);
          await harness.machineController.deleteMachine(_m2.id);
          await tester.pumpAndSettle();
          store.clearWorkspaceScope();
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, isNull);
          expect(store.activeHostScope, _m1.id);
        },
      );

      testWidgets(
        'NAV-P7 host row whose challenge vanished before the tap scopes the host ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          harness.emitTransportPhase(
            _m2.id,
            ConnectionPhase.awaitingHostKey,
            hostKeyChallenge: HostKeyChallenge(
              correlationId: _m2.id,
              handshakeId: 5,
              hostPortKey: _m2.hostPortKey,
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp2,
              isMismatch: false,
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          // The challenge completes while the sheet is open.
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.text('linux-dev'),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(harness.sessionStore.activeHostScope, _m2.id);
          expect(find.byType(HerdrModalDialog), findsNothing);
        },
      );

      testWidgets(
        'NAV-P7 terminal titles are centred on the bar width ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final mode = resolveFeedLayoutMode(size);
          if (mode == FeedLayoutMode.singleColumn) {
            harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
            await tester.pumpAndSettle();
            // Back cell and `!N` cell have different widths; the title still
            // sits on the full bar width.
            final back = tester.getSize(find.byType(HerdrBackButton)).width;
            final triage = tester
                .getSize(find.byType(HerdrPopoverButton).last)
                .width;
            expect(back, isNot(triage));
            expect(
              tester.getCenter(find.byType(HerdrTerminalTitle)).dx,
              closeTo(size.width / 2, 1.0),
            );
          } else if (mode == FeedLayoutMode.landscapeSplit) {
            await tester.tap(
              find.bySemanticsLabel('Expand terminal full width'),
            );
            await tester.pumpAndSettle();
            final back = tester.getSize(find.byType(HerdrBackButton)).width;
            final triage = tester
                .getSize(find.byType(HerdrPopoverButton).last)
                .width;
            expect(back, isNot(triage));
            expect(
              tester.getCenter(find.byType(HerdrPaneTitle)).dx,
              closeTo(size.width / 2, 1.0),
            );
          }
        },
      );

      testWidgets('NAV-P7 a stale triage result leaves LAND-TERM-FULL ($tag)', (
        tester,
      ) async {
        if (resolveFeedLayoutMode(size) != FeedLayoutMode.landscapeSplit) {
          return;
        }
        final intents = ValueNotifier<FeedShellIntent?>(null);
        addTearDown(intents.dispose);
        final harness = await pumpP7Feed(tester, intents: intents);
        await tester.tap(find.bySemanticsLabel('Expand terminal full width'));
        await tester.pumpAndSettle();
        expect(find.byType(HerdrBackButton), findsOneWidget);
        harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
        await tester.pumpAndSettle();
        intents.value = FeedViewStaleHostIntent(_m1.id);
        await tester.pumpAndSettle();
        // The cached Agent no longer keeps the terminal over FEED-STALE.
        expect(find.byType(HerdrBackButton), findsNothing);
        expect(harness.sessionStore.activeHostScope, _m1.id);
        expect(harness.sessionStore.activeEntityView, FeedEntityView.agents);
      });

      testWidgets(
        'NAV-P7 the scope bar x clears the scope and restores the host ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final store = harness.sessionStore;
          store.setHostScope(_m2.id);
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          await tester.pumpAndSettle();
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTelemetryBar),
                  matching: find.byType(HerdrTopBarIconCell),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, isNull);
          expect(store.activeHostScope, _m2.id);
        },
      );

      testWidgets(
        'NAV-P7 a blocked host row recovered before the tap scopes the host ($tag)',
        (tester) async {
          await _setViewport(tester, size);
          final harness = _FeedTestHarness(machines: [_m1, _m2]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await harness.syncMachineLive(_m2.id, _sampleM2Snapshot());
          await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
          await harness.machineController.refreshKnownHostsOnly();
          var hostsOpened = 0;
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () => hostsOpened++,
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          expect(find.text('BLOCKED'), findsWidgets);
          // Storage recovers; the tap lands before the sheet redraws.
          await harness.kvStore.write(
            knownHostsStorageKey,
            _encodeKnownHosts([]),
          );
          await harness.machineController.refreshKnownHostsOnly();
          await tester.tap(
            find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.text('linux-dev'),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(hostsOpened, 0);
          expect(harness.sessionStore.activeHostScope, _m2.id);
        },
      );

      testWidgets(
        'NAV-P7 All Live Hosts keeps its geometry when selected ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          Future<Rect> titleRect() async {
            await tester.tap(find.byType(HerdrPopoverButton).first);
            await tester.pumpAndSettle();
            final r = tester.getRect(
              find
                  .descendant(
                    of: find.byType(HerdrTopSheet),
                    matching: find.textContaining('All Live Hosts'),
                  )
                  .first,
            );
            await tester.tap(_sheetClose());
            await tester.pumpAndSettle();
            return r;
          }

          final selected = await titleRect();
          harness.sessionStore.setHostScope(_m1.id);
          await tester.pumpAndSettle();
          final other = await titleRect();
          expect(selected.width, other.width);
          expect(selected.left, other.left);
        },
      );

      testWidgets(
        'NAV-P7 sheet over LAND-TERM-FULL: live header, density, closed pane ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.landscapeSplit) {
            return;
          }
          final harness = await pumpP7Feed(tester);
          await tester.tap(find.bySemanticsLabel('Expand terminal full width'));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).last);
          await tester.pumpAndSettle();
          expect(tester.getSize(find.byType(HerdrTopBar).last).height, 32.0);
          // Rotating to Portrait redraws the overlay header at 40dp.
          await _setViewport(tester, Size(size.height, size.width));
          await tester.pumpAndSettle();
          expect(tester.getSize(find.byType(HerdrTopBar).last).height, 40.0);
          // The pane closes while the sheet is open: the header says CLOSED.
          final key = harness.sessionStore.focusedDetailPaneKey!;
          harness.sessionStore.markPaneClosed(key);
          harness.gateway.emit(
            EventReceived(
              machineId: key.machineId,
              connectionGeneration: harness.sessionStore
                  .stateFor(key.machineId)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneClosed,
                data: PaneClosedEvent(paneId: key.paneId, workspaceId: 'ws-1'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'NAV-P7 replacing the intents notifier moves the listener ($tag)',
        (tester) async {
          final first = ValueNotifier<FeedShellIntent?>(null);
          final second = ValueNotifier<FeedShellIntent?>(null);
          addTearDown(first.dispose);
          addTearDown(second.dispose);
          await _setViewport(tester, size);
          final harness = _FeedTestHarness(machines: [_m1]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          Widget app(ValueNotifier<FeedShellIntent?> n) => _buildThemedApp(
            brightness: brightness,
            home: FeedShellScreen(
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
              intents: n,
            ),
          );
          await tester.pumpWidget(app(first));
          await tester.pumpAndSettle();
          await tester.pumpWidget(app(second));
          await tester.pumpAndSettle();
          second.value = FeedViewStaleHostIntent(_m1.id);
          await tester.pumpAndSettle();
          expect(second.value, isNull);
          expect(harness.sessionStore.activeHostScope, _m1.id);
        },
      );

      testWidgets(
        'NAV-P7 an expired feed intent is dropped, never replayed ($tag)',
        (tester) async {
          final intents = ValueNotifier<FeedShellIntent?>(null);
          addTearDown(intents.dispose);
          final harness = await pumpP7Feed(tester, intents: intents);
          harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
          harness.sessionStore.setScopedWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          await tester.pumpAndSettle();
          intents.value = FeedViewStaleHostIntent(
            _m1.id,
            createdAt: DateTime.now().subtract(const Duration(seconds: 6)),
          );
          await tester.pumpAndSettle();
          expect(intents.value, isNull);
          // Not applied: the workspace scope the reset would clear is still set.
          expect(
            harness.sessionStore.scopedWorkspaceKey,
            WorkspaceKey(_m1.id, 'ws-1'),
          );
          intents.value = FeedViewStaleHostIntent(_m1.id);
          await tester.pumpAndSettle();
          expect(harness.sessionStore.scopedWorkspaceKey, isNull);
        },
      );

      testWidgets('NAV-P7 FEED-SYNC-ERR row text is not truncated ($tag)', (
        tester,
      ) async {
        // The Acceptance size is the 390dp Portrait column (rails are narrower).
        if (size != const Size(390, 780)) return;
        final harness = await pumpAcceptance(
          tester,
          snapshots: {_m1.id: _sampleM1Snapshot()},
        );
        harness.nextSnapshots.remove(_m2.id);
        harness.emitConnectedSyncing(_m2.id);
        await tester.pumpAndSettle();
        final text = find.text(
          'Channel 2 armed · awaiting Resync (SSH kept alive)',
        );
        expect(text, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(text);
        // The kit row carries this as the 2-line subtitle (a 1-line mono meta
        // ellipsizes at 390dp). Test fonts are wider than Inter, so the wrap
        // itself is not measured here.
        expect(paragraph.maxLines, 2);
        final row = tester.widget<HerdrCliRow>(
          find.ancestor(of: text, matching: find.byType(HerdrCliRow)).first,
        );
        expect(
          row.subtitle,
          'Channel 2 armed · awaiting Resync (SSH kept alive)',
        );
        expect(row.meta, isNull);
      });

      testWidgets(
        'NAV-P7 a triage sheet over Fullscreen redraws its header on resize ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).last);
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTerminalTitle), findsNWidgets(2));
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          // Tablet: the overlay shows the feed's own cells, not the terminal title.
          expect(find.byType(HerdrTerminalTitle), findsNothing);
          // The shell's own bar plus the overlay's: two, not one.
          expect(find.byType(FeedTopBar), findsNWidgets(2));
        },
      );

      testWidgets(
        'NAV-P7 switcher keeps original slots when several panes are retained ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(
            tester,
            machines: [_m1],
            snapshots: {_m1.id: _sampleM1Snapshot()},
          );
          final store = harness.sessionStore;
          void status(String pane, AgentStatus s) => harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: pane,
                  workspaceId: 'ws-1',
                  agentStatus: s,
                ),
              ),
            ),
          );
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.working);
          }
          await tester.pumpAndSettle();
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.setAgentStatusFilter(AgentStatusFilter.working);
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          status('pane-2', AgentStatus.done); // B falls out, keeps slot 2
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_previous')),
          );
          await tester.pumpAndSettle();
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-1'));
          status('pane-1', AgentStatus.done); // A falls out too
          await tester.pumpAndSettle();
          expect(find.text('AGENT 1/3'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_next')),
          );
          await tester.pumpAndSettle();
          // [A, B, C]: next of A is B (a retention-order rebuild gives C).
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-2'));
        },
      );

      testWidgets(
        'NAV-P7 SCOPE WORKSPACE on a workspace that closed does not scope ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          await tester.tap(find.text('#1 api').first);
          await tester.pumpAndSettle();
          expect(find.text('SCOPE WORKSPACE'), findsOneWidget);
          // ws-1 closes between the sheet render and the tap.
          final withoutWs1 = SessionSnapshot(
            protocol: 22,
            version: '0.9.0',
            workspaces: [_sampleM1Snapshot().workspaces[1]],
            tabs: [_sampleM1Snapshot().tabs[1]],
            panes: _sampleM1Snapshot().panes
                .where((p) => p.workspaceId == 'ws-2')
                .toList(),
            layouts: const [],
            agents: _sampleM1Snapshot().agents
                .where((a) => a.workspaceId == 'ws-2')
                .toList(),
          );
          await harness.syncMachineLive(_m1.id, withoutWs1);
          await tester.tap(find.text('SCOPE WORKSPACE'));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.scopedWorkspaceKey, isNull);
        },
      );

      testWidgets(
        'NAV-P7 an AGENTS sheet closes when a resize leaves it without its tab ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          await tester.tap(find.bySemanticsLabel(RegExp(r'^Live agents')));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          // Back to Portrait: Fullscreen's header has no AGENTS tab.
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.fullscreenPaneKey, isNotNull);
          expect(find.byType(HerdrTopSheet), findsNothing);
          expect(
            (tester.state(
              find.byType(FeedShellScreen),
            ) as dynamic).overlayHeaderContextCount,
            0,
          );
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'NAV-P7 Ctrl+R resyncs while the host switcher has focus ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          var resets = 0;
          final previous = harness.gateway.onCommand;
          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ResetSessionSyncBuffer) resets++;
            previous?.call(cmd, gw);
          };
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump(const Duration(milliseconds: 50));
          expect(resets, greaterThan(0));
        },
      );

      testWidgets(
        'NAV-P7 switcher slot survives the list emptying before it regrows ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(
            tester,
            machines: [_m1],
            snapshots: {_m1.id: _sampleM1Snapshot()},
          );
          final store = harness.sessionStore;
          void status(String pane, AgentStatus s) => harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: pane,
                  workspaceId: 'ws-1',
                  agentStatus: s,
                ),
              ),
            ),
          );
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.working);
          }
          await tester.pumpAndSettle();
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.setAgentStatusFilter(AgentStatusFilter.working);
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.done);
          }
          await tester.pumpAndSettle();
          status('pane-1', AgentStatus.working);
          status('pane-3', AgentStatus.working);
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 an Agent that unblocked is not opened by its triage result ($tag)',
        (tester) async {
          final intents = ValueNotifier<FeedShellIntent?>(null);
          addTearDown(intents.dispose);
          final harness = await pumpP7Feed(tester, intents: intents);
          final store = harness.sessionStore;
          final item = store.liveBlockedAgents.firstWhere(
            (BlockedAgentItem b) => b.pane.paneId == 'pane-1',
          );
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: 'pane-1',
                  workspaceId: 'ws-1',
                  agentStatus: AgentStatus.done,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          store.setAgentStatusFilter(AgentStatusFilter.blocked);
          intents.value = FeedOpenAgentIntent(item);
          await tester.pumpAndSettle();
          // The result path returned before touching the feed.
          expect(store.agentStatusFilter, AgentStatusFilter.blocked);
          expect(store.fullscreenPaneKey, isNull);
        },
      );

      testWidgets(
        'NAV-P7 switcher: a pane that rejoined keeps its last place ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(
            tester,
            machines: [_m1],
            snapshots: {_m1.id: _sampleM1Snapshot()},
          );
          final store = harness.sessionStore;
          void status(String pane, AgentStatus s) => harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(
                event: EventKind.paneAgentStatusChanged,
                data: PaneAgentStatusChangedEventData(
                  paneId: pane,
                  workspaceId: 'ws-1',
                  agentStatus: s,
                ),
              ),
            ),
          );
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.working);
          }
          await tester.pumpAndSettle();
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.setAgentStatusFilter(AgentStatusFilter.working);
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          status('pane-2', AgentStatus.done);
          status('pane-1', AgentStatus.done);
          await tester.pumpAndSettle();
          expect(find.text('AGENT 1/2'), findsOneWidget); // [B, C]
          status('pane-2', AgentStatus.working);
          await tester.pumpAndSettle();
          status('pane-2', AgentStatus.done);
          await tester.pumpAndSettle();
          // B rejoined [B, C] and dropped again: still first, not [C, B].
          expect(find.text('AGENT 1/2'), findsOneWidget);

          // [p1, p2, p3] with p2 open; all leave, only p3 returns -> [p2, p3].
          status('pane-1', AgentStatus.working);
          status('pane-2', AgentStatus.working);
          status('pane-3', AgentStatus.working);
          await tester.pumpAndSettle();
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.done);
          }
          await tester.pumpAndSettle();
          status('pane-3', AgentStatus.working);
          await tester.pumpAndSettle();
          expect(find.text('AGENT 1/2'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 Ctrl+R works with focus in a sheet header, not over /machines ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester);
          var resets = 0;
          final previous = harness.gateway.onCommand;
          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ResetSessionSyncBuffer) resets++;
            previous?.call(cmd, gw);
          };
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          final headerButton = find
              .descendant(
                of: find.byType(FeedTopBar).last,
                matching: find.byType(HerdrPopoverButton),
              )
              .last;
          Focus.of(tester.element(headerButton)).requestFocus();
          await tester.pump();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump(const Duration(milliseconds: 50));
          expect(resets, greaterThan(0));

          // NAV-TRIAGE over /machines is not feed-owned: no shortcut.
          Navigator.of(tester.element(find.byType(HerdrTopSheet))).pop();
          await tester.pumpAndSettle();
          resets = 0;
          unawaited(
            showBlockedTriageSheet(
              context: tester.element(find.byType(FeedShellScreen)),
              sessionStore: harness.sessionStore,
              machineController: harness.machineController,
              resyncShortcut: false,
            ),
          );
          await tester.pumpAndSettle();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump(const Duration(milliseconds: 50));
          expect(resets, 0);
        },
      );

      testWidgets(
        'NAV-P7 closed sheets leave no header context behind ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          await pumpAcceptance(tester);
          for (var i = 0; i < 3; i++) {
            await tester.tap(find.byType(HerdrPopoverButton).first);
            await tester.pumpAndSettle();
            Navigator.of(tester.element(find.byType(HerdrTopSheet))).pop();
            await tester.pumpAndSettle();
          }
          final state = tester.state(find.byType(FeedShellScreen)) as dynamic;
          expect(state.overlayHeaderContextCount, 0);
        },
      );

      testWidgets(
        'NAV-P7 !N is hidden once a store block makes the feed unavailable ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          expect(
            find.bySemanticsLabel(RegExp(r'^Blocked triage')),
            findsWidgets,
          );
          await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
          await harness.machineController.refreshKnownHostsOnly();
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsLabel(RegExp(r'^Blocked triage')),
            findsNothing,
          );
        },
      );

      testWidgets(
        'NAV-P7 WS-DETAIL closes when a resize puts Fullscreen under it ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
          await _setViewport(tester, const Size(1024, 768));
          await tester.pumpAndSettle();
          await tester.tap(find.text('#1 api').first);
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.fullscreenPaneKey, isNotNull);
          expect(find.byType(HerdrTopSheet), findsNothing);
          expect(
            (tester.state(
              find.byType(FeedShellScreen),
            ) as dynamic).overlayHeaderContextCount,
            0,
          );
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'NAV-P7 a second header tap during the sheet exit is ignored ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          await pumpAcceptance(tester);
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          final triage = tester.widget<HerdrPopoverButton>(
            find
                .descendant(
                  of: find.byType(FeedTopBar).last,
                  matching: find.byType(HerdrPopoverButton),
                )
                .last,
          );
          // Two taps in the same frame, the second during the exit.
          triage.onPressed!();
          triage.onPressed!();
          await tester.pumpAndSettle();
          // The first tap switched Host Switcher -> Triage; the second did nothing.
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is HerdrPopoverButton && w.open && w.label.startsWith('!'),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          expect(find.byType(FeedShellScreen), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 a released retained pane leaves the Agents switcher ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(
            tester,
            machines: [_m1],
            snapshots: {_m1.id: _sampleM1Snapshot()},
          );
          final store = harness.sessionStore;
          void emit(EventKind kind, EventData data) => harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(event: kind, data: data),
            ),
          );
          void status(String pane, AgentStatus s) => emit(
            EventKind.paneAgentStatusChanged,
            PaneAgentStatusChangedEventData(
              paneId: pane,
              workspaceId: 'ws-1',
              agentStatus: s,
            ),
          );
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.working);
          }
          await tester.pumpAndSettle();
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.setAgentStatusFilter(AgentStatusFilter.working);
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-1'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          status('pane-1', AgentStatus.done); // retained
          await tester.pumpAndSettle();
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          emit(
            EventKind.paneAgentDetected,
            const PaneAgentDetectedEvent(
              paneId: 'pane-1',
              workspaceId: 'ws-1',
              released: true,
              finalStatus: AgentStatus.idle,
            ),
          );
          await tester.pumpAndSettle();
          // pane-1 is a Shell now: not counted, never opened by an arrow.
          expect(find.text('AGENT 1/2'), findsOneWidget);
        },
      );

      test(
        'NAV-P7 switcher merge keeps a pane before its eligible neighbour',
        () {
          final a = PaneKey(_m1.id, 'a');
          final b = PaneKey(_m1.id, 'b');
          final c = PaneKey(_m1.id, 'c');
          // B stayed open; A moved after C on the desktop and came back.
          expect(mergeSwitcherOrder([a, b, c], [c, a]), [b, c, a]);
          // Nothing eligible: the remembered order stands.
          expect(mergeSwitcherOrder([a, b, c], const []), [a, b, c]);
        },
      );

      testWidgets(
        'NAV-P7 a sheet closes when the feed becomes unavailable under it ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester);
          await tester.tap(
            find.bySemanticsLabel(RegExp(r'^Blocked triage')).first,
          );
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
          await harness.machineController.refreshKnownHostsOnly();
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsNothing);
          expect(
            (tester.state(
              find.byType(FeedShellScreen),
            ) as dynamic).overlayHeaderContextCount,
            0,
          );
        },
      );

      testWidgets(
        'NAV-P7 switcher follows a pane that pane_moved gave a new ID ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(
            tester,
            machines: [_m1],
            snapshots: {_m1.id: _sampleM1Snapshot()},
          );
          final store = harness.sessionStore;
          void emit(EventKind kind, EventData data) => harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(event: kind, data: data),
            ),
          );
          void status(String pane, AgentStatus s) => emit(
            EventKind.paneAgentStatusChanged,
            PaneAgentStatusChangedEventData(
              paneId: pane,
              workspaceId: 'ws-1',
              agentStatus: s,
            ),
          );
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.working);
          }
          await tester.pumpAndSettle();
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.setAgentStatusFilter(AgentStatusFilter.working);
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          status('pane-2', AgentStatus.done);
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          emit(
            EventKind.paneMoved,
            PaneMovedEvent(
              previousPaneId: 'pane-2',
              previousWorkspaceId: 'ws-1',
              previousTabId: 'tab-1',
              pane: _pane(
                id: 'pane-2-moved',
                wsId: 'ws-1',
                tabId: 'tab-moved',
                label: 'codex-review',
                status: AgentStatus.done,
              ),
              createdTab: _tab(
                id: 'tab-moved',
                wsId: 'ws-1',
                number: 3,
                label: '',
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-2-moved'));
          expect(find.text('AGENT 2/3'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 switcher keeps a filtered-out pane that pane_moved renamed ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(
            tester,
            machines: [_m1],
            snapshots: {_m1.id: _sampleM1Snapshot()},
          );
          final store = harness.sessionStore;
          void emit(EventKind kind, EventData data) => harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: EventEnvelope(event: kind, data: data),
            ),
          );
          void status(String pane, AgentStatus s) => emit(
            EventKind.paneAgentStatusChanged,
            PaneAgentStatusChangedEventData(
              paneId: pane,
              workspaceId: 'ws-1',
              agentStatus: s,
            ),
          );
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            status(p, AgentStatus.working);
          }
          await tester.pumpAndSettle();
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.setAgentStatusFilter(AgentStatusFilter.working);
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-1'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          status('pane-1', AgentStatus.done);
          await tester.pumpAndSettle();
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            preserveStatusFilter: true,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          emit(
            EventKind.paneMoved,
            PaneMovedEvent(
              previousPaneId: 'pane-1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 'tab-1',
              pane: _pane(
                id: 'pane-1-moved',
                wsId: 'ws-1',
                tabId: 'tab-moved',
                label: 'claude-1',
                status: AgentStatus.done,
              ),
              createdTab: _tab(
                id: 'tab-moved',
                wsId: 'ws-1',
                number: 3,
                label: '',
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-2'));
          expect(find.text('AGENT 2/3'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 host switcher footer stays reachable in a 120dp window ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester, pump: false);
          var hostsOpened = 0;
          await _setViewport(tester, const Size(844, 120));
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () => hostsOpened++,
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('MANAGE HOSTS'),
            40,
            scrollable: find
                .descendant(
                  of: find.byType(HerdrTopSheet),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.tap(find.text('MANAGE HOSTS'));
          await tester.pumpAndSettle();
          expect(hostsOpened, 1);
        },
      );

      testWidgets(
        'NAV-P7 sheet footer stays pinned when it fits a 260dp window ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester, pump: false);
          await _setViewport(tester, const Size(844, 260));
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsLabel(RegExp(r'^Blocked triage')).first,
          );
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: find.descendant(
                of: find.byType(HerdrTopSheet),
                matching: find.byType(SingleChildScrollView),
              ),
              matching: find.text('MANAGE HOSTS'),
            ),
            findsNothing,
          );
          expect(find.text('MANAGE HOSTS'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 two counter activations open one NAV-AGENTS sheet ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(tester);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
          await tester.pumpAndSettle();
          final counter = find.byKey(
            const ValueKey<String>('feed_agent_switcher_counter'),
          );
          final inkwell = tester.widget<InkWell>(counter);
          inkwell.onTap!();
          inkwell.onTap!();
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          Navigator.of(tester.element(find.byType(HerdrTopSheet))).pop();
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsNothing);
          expect(find.byType(FeedShellScreen), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 a shrinking window never overflows an open sheet ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          final harness = await pumpAcceptance(tester, pump: false);
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: FeedShellScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onOpenHosts: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrPopoverButton).first);
          await tester.pumpAndSettle();
          // Pinned while it fits.
          Finder inScroll() => find.descendant(
            of: find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.byType(SingleChildScrollView),
            ),
            matching: find.text('MANAGE HOSTS'),
          );
          expect(inScroll(), findsNothing);
          await _setViewport(tester, const Size(844, 120));
          await tester.pump();
          // The very frame of the resize: no overflow, footer scrolls already.
          expect(tester.takeException(), isNull);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(inScroll(), findsOneWidget);
          // Under 240dp yet still fits (210): the measured heights decide, not a guess.
          await _setViewport(tester, const Size(844, 210));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(inScroll(), findsNothing);
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(inScroll(), findsNothing);
        },
      );

      testWidgets(
        'NAV-P7 a queued NAV-AGENTS does not cover a dialog that opened first ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.singleColumn) {
            return;
          }
          final harness = await pumpAcceptance(tester);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
          await tester.pumpAndSettle();
          final counter = tester.widget<InkWell>(
            find.byKey(const ValueKey<String>('feed_agent_switcher_counter')),
          );
          counter.onTap!();
          // The security dialog opens in the same frame, before the sheet.
          unawaited(
            showDialog<void>(
              context: tester.element(find.byType(FeedShellScreen)),
              builder: (_) => const AlertDialog(title: Text('SECURITY')),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('SECURITY'), findsOneWidget);
          expect(find.byType(HerdrTopSheet), findsNothing);
        },
      );
    }
  }
}
