import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:dartssh2/dartssh2.dart' show SSHKeyPair;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/keys_list_screen.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/navigation/navigation.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/terminal/ansi_parser.dart';
import 'package:herdr_anywhere/src/terminal/pane_terminal.dart';
import 'package:herdr_anywhere/src/terminal/terminal_keys.dart';
import 'package:herdr_anywhere/src/terminal/terminal_output.dart';
import 'package:herdr_anywhere/src/terminal/terminal_settings.dart';
import 'package:herdr_anywhere/src/terminal/terminal_viewport.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../machines/test_harness.dart';
import '../nav_goldens/shot.dart' as shot;
import '../support/mock_ssh_server.dart';
import '../transport/mock_ssh_integration_test.dart'
    show realShellExecHandler, startMockHerdrSocket;
import 'nav_icon_finders.dart';
import 'terminal_test_helpers.dart';

part 'trm_terminal_scenarios.dart';
part 'trm_input_scenarios.dart';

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

/// Scopes the feed through its workspace header.
Future<void> _scopeWsViaUi(WidgetTester tester, String label) async {
  if (find.byType(HerdrWorkspaceTitle).evaluate().isNotEmpty) {
    await _tapNav(tester, find.byType(HerdrBackButton).first);
  }
  final parts = label.split(':');
  await _tapNav(
    tester,
    find.widgetWithText(HerdrWorkspaceHeader, '#${parts[0]} ${parts[1]}'),
  );
}

Future<void> _sendCtrlR(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

/// Opens host management from the feed triage footer.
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

List<Route<dynamic>> _appRoutes(WidgetTester tester) {
  final observer =
      tester
              .widget<MaterialApp>(find.byType(MaterialApp))
              .navigatorObservers!
              .single
          as dynamic;
  return (observer.routes as List).cast<Route<dynamic>>();
}

void _expectAppPages(WidgetTester tester, List<String> paths) {
  expect([
    for (final route in _appRoutes(tester).whereType<PageRoute<dynamic>>())
      Uri.parse(route.settings.name!).path,
  ], paths);
}

FeedShellScreen _mountedFeed(WidgetTester tester) => tester
    .widget<FeedShellScreen>(find.byType(FeedShellScreen, skipOffstage: false));

Future<_FeedTestHarness> _launchNavP8(
  WidgetTester tester, {
  List<MachineProfile>? machines,
  String? initialRoute,
  bool locked = false,
  Brightness? brightness,
  PaneTerminalBuilder? paneBodyBuilder,
}) async {
  if (brightness != null) {
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  }
  final harness = _FeedTestHarness(machines: machines ?? [_m1, _m2]);
  if (locked) {
    harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
        PlatformException(code: 'locked');
  }
  addTearDown(harness.dispose);
  await tester.pumpWidget(
    MyApp(
      initialRoute: initialRoute,
      machineRepository: harness.machineRepo,
      knownHostRepository: harness.knownHostRepo,
      transportPool: harness.pool,
      now: harness.nowFn,
      paneBodyBuilder: paneBodyBuilder,
    ),
  );
  await tester.pumpAndSettle();
  for (final host in machines ?? [_m1, _m2]) {
    if (!locked && host == _m1) {
      await harness.syncMachineLive(host.id, _sampleM1Snapshot());
    }
    if (!locked && host == _m2) {
      await harness.syncMachineLive(host.id, _sampleM2Snapshot());
    }
  }
  await tester.pumpAndSettle();
  return harness;
}

Future<void> _tapNav(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _backNav(WidgetTester tester, {required bool system}) async {
  if (system) {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  } else {
    await _tapNav(tester, find.byType(HerdrBackButton));
  }
}

Future<void> _expectPlatformBackFromRoot(
  WidgetTester tester,
  String path,
) async {
  final routes = _appRoutes(tester).toList();
  _expectAppPages(tester, [path]);
  expect(find.byType(HerdrBackButton), findsNothing);
  var appPops = 0;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'SystemNavigator.pop') appPops++;
    return null;
  });
  try {
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(appPops, 1);
    expect(_appRoutes(tester), routes);
  } finally {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  }
}

Future<void> _backGesture(
  WidgetTester tester,
  String method, [
  Map<String, Object>? arguments,
]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );
  await tester.pump();
}

void _moveSamplePane(
  _FeedTestHarness harness,
  String paneId, {
  required bool intoScope,
}) {
  final state = harness.sessionStore.stateFor(_m1.id)!;
  final pane = state.snapshot!.paneById(paneId)!;
  harness.gateway.emit(
    EventReceived(
      machineId: _m1.id,
      connectionGeneration: state.connectionGeneration,
      envelope: EventEnvelope(
        event: EventKind.paneMoved,
        data: PaneMovedEvent(
          previousPaneId: paneId,
          previousWorkspaceId: pane.workspaceId,
          previousTabId: pane.tabId,
          pane: _pane(
            id: paneId,
            wsId: intoScope ? 'ws-1' : 'ws-2',
            tabId: intoScope ? 'tab-1' : 'tab-2',
            label: pane.label!,
            status: pane.agentStatus,
          ),
        ),
      ),
    ),
  );
}

void _navP9Tests() {
  const layouts = [Size(390, 780), Size(844, 390), Size(1024, 768)];
  for (final size in layouts) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'NAV-P9 direct scope and two back actions $size $brightness',
        (tester) async {
          await _setViewport(tester, size);
          await _launchNavP8(tester, brightness: brightness);
          final workspace = WorkspaceKey(_m1.id, 'ws-1');
          final scoped = find.byType(HerdrWorkspaceTitle);
          final topBar = find.byType(HerdrTopBar);
          final rail = size != layouts.first;
          final tablet = size == layouts.last;

          await _tapNav(tester, find.text('All Live Hosts (2)'));
          final feed = _mountedFeed(tester);
          final store = feed.sessionStore;
          final route = ModalRoute.of(
            tester.element(find.byType(FeedShellScreen)),
          );
          if (rail) {
            store.setFocusedDetailPane(PaneKey(_m1.id, 'pane-4'));
            await tester.pumpAndSettle();
          }
          await _scopeWsViaUi(tester, '1:api');
          expect(store.scopedWorkspaceKey, workspace);
          if (rail) {
            expect(store.focusedDetailPaneKey, PaneKey(_m1.id, 'pane-1'));
          }
          final host = find.descendant(
            of: scoped,
            matching: find.text(_m1.name),
          );
          final name = find.descendant(
            of: scoped,
            matching: find.text('#1 api'),
          );
          final triage = find.descendant(
            of: topBar,
            matching: find.byType(HerdrPopoverButton),
          );
          expect(host, findsOneWidget);
          expect(name, findsOneWidget);
          expect(
            tester.getCenter(host).dy,
            lessThan(tester.getCenter(name).dy),
          );
          expect(tester.getCenter(scoped).dx, closeTo(size.width / 2, 1));
          expect(
            tester.getRect(scoped).right,
            lessThan(tester.getRect(triage).left),
          );
          expect(find.byType(HerdrWorkspaceHeader), findsNothing);
          expect(find.byType(HerdrTopSheet), findsNothing);
          for (final row in tester.widgetList<HerdrAgentRow>(
            find.byType(HerdrAgentRow),
          )) {
            expect(row.monospaceSubtitle, isFalse);
          }
          final firstRow = tester.getRect(find.byType(HerdrAgentRow).first);
          expect(firstRow.left, rail ? (tablet ? 8 : 6) : 0);
          if (!rail) {
            expect(firstRow.width, size.width);
            expect(
              firstRow.top,
              tester.getRect(find.byType(HerdrEntitySwitchBar)).bottom,
            );
          }
          expect(
            find.byKey(const PageStorageKey('feed_ws_filter_strip')),
            findsNothing,
          );
          expect(find.textContaining(RegExp(r'│ rev:\d+')), findsNothing);
          expect(find.text('AGENTS (3)'), findsOneWidget);
          expect(find.text('!2'), findsOneWidget);
          expect(route?.popDisposition, RoutePopDisposition.doNotPop);

          await _tapNav(tester, triage);
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          final triageRow = tester.widget<HerdrAgentRow>(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.widgetWithText(HerdrAgentRow, 'claude-1'),
            ),
          );
          expect(triageRow.monospaceSubtitle, isTrue);
          expect(triageRow.subtitle, startsWith('#1 api'));
          await _backNav(tester, system: true);
          expect(store.scopedWorkspaceKey, workspace);
          expect(find.byType(HerdrTopSheet), findsNothing);

          if (tablet) {
            await _tapNav(tester, find.text('SPLIT 2'));
            expect(scoped, findsOneWidget);
            expect(host, findsOneWidget);
            expect(name, findsOneWidget);
            expect(store.dualRightPaneKey, isNotNull);
            await _backNav(tester, system: true);
            expect(store.scopedWorkspaceKey, workspace);
            expect(scoped, findsOneWidget);
          }

          await _backNav(tester, system: false);
          _expectAppPages(tester, ['/hosts', '/feed']);
          expect(_mountedFeed(tester), same(feed));
          expect(store.activeHostScope, isNull);
          expect(scoped, findsNothing);
          expect(find.text('ALL HOSTS'), findsOneWidget);
          if (tablet) {
            await _tapNav(tester, find.text('SPLIT 2'));
            expect(find.text('ALL HOSTS'), findsOneWidget);
            await _backNav(tester, system: true);
          }
          await _backNav(tester, system: true);
          _expectAppPages(tester, ['/hosts']);

          await _tapNav(tester, find.text(_m1.name));
          if (rail) {
            store.setFocusedDetailPane(PaneKey(_m1.id, 'pane-2'));
            await tester.pumpAndSettle();
          }
          await _scopeWsViaUi(tester, '1:api');
          if (rail) {
            expect(store.focusedDetailPaneKey, PaneKey(_m1.id, 'pane-2'));
          }
          await _backNav(tester, system: true);
          _expectAppPages(tester, ['/hosts', '/feed']);
          expect(store.activeHostScope, _m1.id);
          expect(find.text(_m1.name), findsWidgets);
          if (tablet) {
            await _tapNav(tester, find.text('SPLIT 2'));
            expect(
              find.descendant(of: topBar, matching: find.text(_m1.name)),
              findsOneWidget,
            );
            await _backNav(tester, system: true);
          }
          await _tapNav(tester, find.text('SHELLS (1)'));
          await _scopeWsViaUi(tester, '2:mobile');
          expect(scoped, findsOneWidget);
          expect(find.byType(HerdrWorkspaceHeader), findsNothing);
          await _backNav(tester, system: true);
          await _backNav(tester, system: true);
          _expectAppPages(tester, ['/hosts']);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'NAV-P9 scoping and back keep the Portrait viewport mounted in ${brightness.name}',
      (tester) async {
        await _setViewport(tester, layouts.first);
        await _launchNavP8(
          tester,
          initialRoute: '/feed',
          brightness: brightness,
        );
        final store = _mountedFeed(tester).sessionStore;
        final owner = find.byKey(const ValueKey<String>('vp_list_agents'));
        final list = find.byKey(
          const ValueKey<String>('feed_list_agents_view'),
        );
        final ownerState = tester.state(owner);
        final listElement = tester.element(list);

        await _scopeWsViaUi(tester, '1:api');
        expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
        expect(tester.state(owner), same(ownerState));
        expect(tester.element(list), same(listElement));

        await _backNav(tester, system: false);
        expect(store.scopedWorkspaceKey, isNull);
        expect(tester.state(owner), same(ownerState));
        expect(tester.element(list), same(listElement));
      },
    );

    for (final size in layouts.skip(1)) {
      testWidgets(
        'NAV-P9 scoping and back keep the stage mounted at $size in ${brightness.name}',
        (tester) async {
          await _setViewport(tester, size);
          final pane = find.byKey(const ValueKey('stage pane body'));
          await _launchNavP8(
            tester,
            initialRoute: '/feed',
            brightness: brightness,
            paneBodyBuilder: (context, args) => StatefulBuilder(
              key: const ValueKey('stage pane body'),
              builder: (context, setState) => Text(args.pane.paneId),
            ),
          );
          final store = _mountedFeed(tester).sessionStore;
          final focused = PaneKey(_m1.id, 'pane-2');
          store.setFocusedDetailPane(focused);
          await tester.pumpAndSettle();
          final element = tester.element(pane);
          final state = tester.state(pane);

          for (final system in [false, true]) {
            await _scopeWsViaUi(tester, '1:api');
            expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
            expect(store.focusedDetailPaneKey, focused);
            expect(tester.element(pane), same(element));
            expect(tester.state(pane), same(state));

            await _backNav(tester, system: system);
            expect(store.scopedWorkspaceKey, isNull);
            expect(store.focusedDetailPaneKey, focused);
            expect(tester.element(pane), same(element));
            expect(tester.state(pane), same(state));
          }
        },
      );

      testWidgets(
        'NAV-P9 a new scoped rail opens on the desktop focus at $size in ${brightness.name}',
        (tester) async {
          await _setViewport(tester, layouts.first);
          final harness = await _launchNavP8(
            tester,
            initialRoute: '/feed',
            brightness: brightness,
          );
          final store = _mountedFeed(tester).sessionStore;
          final desktopFocus = PaneKey(_m1.id, 'pane-2');
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: store
                  .stateFor(_m1.id)!
                  .connectionGeneration,
              envelope: const EventEnvelope(
                event: EventKind.paneFocused,
                data: PaneFocusedEvent(paneId: 'pane-2', workspaceId: 'ws-1'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(store.stateFor(_m1.id)!.snapshot!.focusedPaneId, 'pane-2');
          await _scopeWsViaUi(tester, '1:api');
          expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
          expect(store.focusedDetailPaneKey, isNull);

          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(store.focusedDetailPaneKey, desktopFocus);
          expect(
            find.descendant(
              of: find.byType(FeedStageHeader),
              matching: find.text('codex-review'),
            ),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'NAV-P9 rail clamps after scoping in Portrait at $size in ${brightness.name}',
        (tester) async {
          await _setViewport(tester, size);
          await _launchNavP8(
            tester,
            initialRoute: '/feed',
            brightness: brightness,
          );
          final store = _mountedFeed(tester).sessionStore;
          final stage = find.byType(FeedStageHeader);
          store.setFocusedDetailPane(PaneKey(_m1.id, 'pane-4'));
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: stage, matching: find.text('claude-ui')),
            findsOneWidget,
          );

          tester.view.physicalSize = layouts.first;
          await tester.pumpAndSettle();
          expect(stage, findsNothing);
          await _scopeWsViaUi(tester, '1:api');

          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
          expect(store.focusedDetailPaneKey, PaneKey(_m1.id, 'pane-1'));
          expect(
            find.descendant(of: stage, matching: find.text('claude-1')),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'NAV-P9 rail scope retains a closed stage at $size in ${brightness.name}',
        (tester) async {
          await _setViewport(tester, size);
          await _launchNavP8(
            tester,
            initialRoute: '/feed',
            brightness: brightness,
          );
          final store = _mountedFeed(tester).sessionStore;
          final closed = PaneKey(_m1.id, 'pane-1');
          store.setFocusedDetailPane(closed);
          store.markPaneClosed(closed);
          await tester.pumpAndSettle();
          final warning = find.text('PANE CLOSED ON HOST');
          final closedStage = tester.element(warning);

          await _scopeWsViaUi(tester, '1:prod');
          expect(store.scopedWorkspaceKey, WorkspaceKey(_m2.id, 'ws-m2-1'));
          expect(store.focusedDetailPaneKey, closed);
          expect(tester.element(warning), same(closedStage));
          await _tapNav(tester, find.text('DISMISS'));
          expect(warning, findsNothing);
          expect(store.focusedDetailPaneKey, PaneKey(_m2.id, 'pane-m2-1'));
          expect(store.scopedWorkspaceKey, WorkspaceKey(_m2.id, 'ws-m2-1'));
        },
      );
    }

    testWidgets(
      'NAV-P9 JUMP clears scope when it picks the workspace host in ${brightness.name}',
      (tester) async {
        await _setViewport(tester, layouts.last);
        await _launchNavP8(
          tester,
          initialRoute: '/feed',
          brightness: brightness,
        );
        final store = _mountedFeed(tester).sessionStore;
        expect(store.activeHostScope, isNull);
        await _scopeWsViaUi(tester, '1:api');
        store.setFocusedDetailPane(PaneKey(_m1.id, 'pane-2'));
        await tester.pumpAndSettle();

        final jump = find.byType(HerdrPeekBar);
        expect(
          find.descendant(
            of: jump,
            matching: find.textContaining(
              'next blocked: claude-1',
              findRichText: true,
            ),
          ),
          findsOneWidget,
        );
        await _tapNav(tester, jump);
        expect(store.focusedDetailPaneKey, PaneKey(_m1.id, 'pane-1'));
        expect(store.scopedWorkspaceKey, isNull);
        expect(store.activeHostScope, _m1.id);
        expect(
          ModalRoute.of(tester.element(find.byType(FeedShellScreen)))
              ?.popDisposition,
          RoutePopDisposition.pop,
        );
        await _scopeWsViaUi(tester, '1:api');
        expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
        await _backNav(tester, system: false);
        expect(store.scopedWorkspaceKey, isNull);
        expect(store.activeHostScope, _m1.id);
        _expectAppPages(tester, ['/hosts', '/feed']);
        await _backNav(tester, system: false);
        _expectAppPages(tester, ['/hosts']);
      },
    );

    testWidgets(
      'NAV-P9 host triage clears scope when its intent is rejected in ${brightness.name}',
      (tester) async {
        await _setViewport(tester, layouts.first);
        final harness = await _launchNavP8(
          tester,
          initialRoute: '/feed',
          brightness: brightness,
        );
        final store = _mountedFeed(tester).sessionStore;
        final workspace = WorkspaceKey(_m1.id, 'ws-1');
        expect(store.activeHostScope, isNull);
        await _scopeWsViaUi(tester, '1:api');
        await _openHostsFromFeed(tester);
        _expectAppPages(tester, ['/hosts', '/hosts/manage']);
        await _tapNav(tester, find.byType(HerdrPopoverButton));
        final row = find.descendant(
          of: find.byType(HerdrTopSheet),
          matching: find.text('claude-1'),
        );
        await tester.ensureVisible(row);
        await tester.tap(row);
        // Let the picker accept the blocked row, then unblock it before the
        // scheduled navigation dispatches the intent.
        await tester.idle();
        expect(store.scopedWorkspaceKey, workspace);
        harness.gateway.emit(
          EventReceived(
            machineId: _m1.id,
            connectionGeneration: store.stateFor(_m1.id)!.connectionGeneration,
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

        _expectAppPages(tester, ['/hosts', '/feed']);
        expect(store.fullscreenPaneKey, isNull);
        expect(store.scopedWorkspaceKey, isNull);
        expect(store.activeHostScope, _m1.id);
        expect(
          ModalRoute.of(tester.element(find.byType(FeedShellScreen)))
              ?.popDisposition,
          RoutePopDisposition.pop,
        );
        await _scopeWsViaUi(tester, '1:api');
        expect(store.scopedWorkspaceKey, workspace);
        await _backNav(tester, system: true);
        expect(store.scopedWorkspaceKey, isNull);
        expect(store.activeHostScope, _m1.id);
        _expectAppPages(tester, ['/hosts', '/feed']);
        await _backNav(tester, system: true);
        _expectAppPages(tester, ['/hosts']);
      },
    );
  }

  for (final focusSyncPending in [false, true]) {
    testWidgets('NAV-P9 clamps a scoped rail before rotation sync catches up '
        '(focus sync pending: $focusSyncPending)', (tester) async {
      await _setViewport(tester, layouts[1]);
      await _launchNavP8(tester, initialRoute: '/feed');
      final store = _mountedFeed(tester).sessionStore;
      final stage = find.byType(FeedStageHeader);
      final outsidePane = PaneKey(_m1.id, 'pane-4');
      store.setFocusedDetailPane(outsidePane);
      await tester.pumpAndSettle();
      expect(stage, findsOneWidget);

      final binding = tester.binding;
      void buildWithoutPostFrame() =>
          binding.buildOwner!.buildScope(binding.rootElement!);
      if (focusSyncPending) {
        // Queue a post-frame focus update for a different host.
        store.setHostScope(_m2.id);
        buildWithoutPostFrame();
        expect(store.focusedDetailPaneKey, outsidePane);
        store.setHostScope(null);
      }

      // Build both orientations before the first rotation's post-frame sync.
      tester.view.physicalSize = layouts.first;
      buildWithoutPostFrame();
      expect(stage, findsNothing);
      final workspace = WorkspaceKey(_m1.id, 'ws-1');
      store.scopeWorkspace(workspace);
      tester.view.physicalSize = layouts[1];
      buildWithoutPostFrame();
      expect(stage, findsOneWidget);
      expect(store.focusedDetailPaneKey, outsidePane);

      await tester.pumpAndSettle();
      expect(store.scopedWorkspaceKey, workspace);
      expect(store.focusedDetailPaneKey, PaneKey(_m1.id, 'pane-1'));
      expect(
        find.descendant(of: stage, matching: find.text('claude-1')),
        findsOneWidget,
      );
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('NAV-P9 scoped and terminal gestures on ${platform.name}', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await _setViewport(tester, layouts.first);
      await _launchNavP8(tester, initialRoute: '/feed');
      final feed = _mountedFeed(tester);
      final store = feed.sessionStore;
      final route = _appRoutes(tester).last as PageRoute<dynamic>;
      await _scopeWsViaUi(tester, '1:api');
      final ws = store.scopedWorkspaceKey;
      expect(route.popGestureEnabled, isFalse);
      store.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
      await tester.pumpAndSettle();
      expect(_appRoutes(tester).last, isNot(same(route)));
      expect(
        (_appRoutes(tester).last as PageRoute<dynamic>).popGestureEnabled,
        isTrue,
      );
      await _backNav(tester, system: true);
      expect(_appRoutes(tester).last, same(route));
      expect(store.scopedWorkspaceKey, ws);

      if (platform == TargetPlatform.iOS) {
        await tester.dragFrom(const Offset(2, 350), const Offset(360, 0));
        await tester.pumpAndSettle();
        expect(store.scopedWorkspaceKey, ws);
        await _backNav(tester, system: false);
      } else {
        await _backGesture(tester, 'startBackGesture', {
          'touchOffset': <double>[5, 200],
          'progress': 0.0,
          'swipeEdge': 0,
        });
        expect(route.navigator!.userGestureInProgress, isFalse);
        expect(store.scopedWorkspaceKey, ws);
        await _backNav(tester, system: true);
      }
      expect(_appRoutes(tester).last, same(route));
      expect(store.scopedWorkspaceKey, isNull);
      expect(route.popGestureEnabled, isTrue);
      await _backNav(tester, system: true);
      _expectAppPages(tester, ['/hosts']);
    });
  }

  testWidgets('NAV-P9 NAV-HOSTS selections keep or replace workspace scope', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    await _launchNavP8(tester, initialRoute: '/feed');
    final store = _mountedFeed(tester).sessionStore;
    final ws = WorkspaceKey(_m1.id, 'ws-1');

    Future<void> selectFromHosts(String name) async {
      Navigator.of(tester.element(find.byType(FeedShellScreen))).pop();
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts']);
      await _tapNav(tester, find.text(name));
    }

    await _scopeWsViaUi(tester, '1:api');
    await selectFromHosts(_m1.name);
    expect(store.scopedWorkspaceKey, ws);
    await _backNav(tester, system: false);
    expect(store.activeHostScope, _m1.id);
    await _scopeWsViaUi(tester, '1:api');
    await selectFromHosts(_m2.name);
    expect(store.scopedWorkspaceKey, isNull);
    expect(store.activeHostScope, _m2.id);
    await _backNav(tester, system: true);
    await _tapNav(tester, find.text(_m1.name));
    await _scopeWsViaUi(tester, '1:api');
    await selectFromHosts('All Live Hosts (2)');
    expect(store.scopedWorkspaceKey, isNull);
    expect(store.activeHostScope, isNull);
  });

  for (final size in layouts) {
    testWidgets(
      'NAV-P9 offsets are independent by workspace and entity $size',
      (tester) async {
        await _setViewport(tester, size);
        final harness = await _launchNavP8(tester, initialRoute: '/feed');
        final store = _mountedFeed(tester).sessionStore;
        final sample = _sampleM1Snapshot();
        await harness.syncMachineLive(
          _m1.id,
          SessionSnapshot(
            protocol: sample.protocol,
            version: sample.version,
            workspaces: sample.workspaces,
            tabs: sample.tabs,
            panes: [
              ...sample.panes,
              for (var ws = 1; ws <= 2; ws++)
                for (var n = 0; n < 48; n++)
                  _pane(
                    id: 'list-$ws-$n',
                    wsId: 'ws-$ws',
                    tabId: 'tab-$ws',
                    label: 'pane $n',
                  ),
            ],
            layouts: sample.layouts,
            agents: [
              ...sample.agents,
              for (var ws = 1; ws <= 2; ws++)
                for (var n = 0; n < 24; n++)
                  _agent(
                    paneId: 'list-$ws-$n',
                    wsId: 'ws-$ws',
                    tabId: 'tab-$ws',
                    name: 'agent $n',
                  ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        ScrollPosition position() => tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(CustomScrollView).first,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        void expectOffset(double offset) =>
            expect(position().pixels, closeTo(offset, 0.1));
        Future<void> jumpTo(double offset) async {
          position().jumpTo(offset);
          await tester.pump();
        }

        await jumpTo(12);
        await tester.tap(
          find.widgetWithText(HerdrWorkspaceHeader, '#1 api').hitTestable(),
        );
        await tester.pumpAndSettle();
        expectOffset(0);
        await jumpTo(110);
        await _tapNav(tester, find.text('SHELLS (24)'));
        expectOffset(0);
        await jumpTo(160);
        await _tapNav(tester, find.text('AGENTS (27)'));
        expectOffset(110);
        await _backNav(tester, system: false);
        expectOffset(12);

        // Scope the other workspace without moving the unscoped viewport.
        store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-2'));
        await tester.pumpAndSettle();
        expectOffset(0);
        await jumpTo(210);
        await _backNav(tester, system: true);
        expectOffset(12);
        store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-2'));
        await tester.pumpAndSettle();
        expectOffset(210);
        await _backNav(tester, system: true);
        await _scopeWsViaUi(tester, '1:api');
        expectOffset(110);
        await _tapNav(tester, find.text('SHELLS (24)'));
        expectOffset(160);
      },
    );
  }

  for (final reason in [
    'workspace closed',
    'last agent closed',
    'empty view',
  ]) {
    testWidgets('NAV-P9 automatic scope clear after $reason', (tester) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester, initialRoute: '/feed');
      final store = _mountedFeed(tester).sessionStore;
      store.setHostScope(_m2.id);
      store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-2'));
      await tester.pumpAndSettle();
      expect(find.byType(HerdrWorkspaceTitle), findsOneWidget);

      final gen = store.stateFor(_m1.id)!.connectionGeneration;
      switch (reason) {
        case 'workspace closed':
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen,
              envelope: const EventEnvelope(
                event: EventKind.workspaceClosed,
                data: WorkspaceClosedEvent(workspaceId: 'ws-2'),
              ),
            ),
          );
        case 'last agent closed':
          harness.gateway.emit(
            EventReceived(
              machineId: _m1.id,
              connectionGeneration: gen,
              envelope: const EventEnvelope(
                event: EventKind.paneClosed,
                data: PaneClosedEvent(paneId: 'pane-4', workspaceId: 'ws-2'),
              ),
            ),
          );
        case 'empty view':
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          await tester.pumpAndSettle();
          await _tapNav(tester, find.text('SHELLS (0)'));
      }
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts', '/feed']);
      expect(store.scopedWorkspaceKey, isNull);
      expect(store.activeHostScope, _m2.id);
      expect(find.byType(HerdrWorkspaceTitle), findsNothing);
    });
  }
}

void _navP8Tests() {
  const layouts = [
    Size(390, 780),
    Size(768, 1024),
    Size(844, 390),
    Size(1024, 768),
  ];
  const startGesture = {
    'touchOffset': <double>[5, 200],
    'progress': 0.0,
    'swipeEdge': 0,
  };

  void expectHeader(WidgetTester tester, String title, {required bool back}) {
    final bar = find.byType(HerdrTopBar).first;
    Finder cell(Finder match) => find.descendant(of: bar, matching: match);
    final heading = cell(find.text(title));
    final triage = cell(find.byType(HerdrPopoverButton));
    expect(heading, findsOneWidget);
    expect(triage, findsOneWidget);
    expect(
      tester.getCenter(heading).dx,
      closeTo(tester.view.physicalSize.width / 2, 1),
    );
    final chevron = cell(find.byType(HerdrBackButton));
    expect(chevron, back ? findsOneWidget : findsNothing);
    if (back) {
      expect(
        tester.getCenter(chevron).dx,
        lessThan(tester.getCenter(heading).dx),
      );
    }
    expect(
      tester.getCenter(triage).dx,
      greaterThan(tester.getCenter(heading).dx),
    );
  }

  for (final brightness in Brightness.values) {
    for (final size in layouts) {
      testWidgets('NAV-P8 Hosts and feed headers $brightness $size', (
        tester,
      ) async {
        await _setViewport(tester, size);
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final harness = await _launchNavP8(tester);
        _expectAppPages(tester, ['/hosts']);
        expectHeader(tester, 'HOSTS │ 2 LIVE', back: false);
        expect(find.byType(HerdrTopBarIconCell), findsNothing);
        expect(find.text('All Live Hosts (2)'), findsOneWidget);
        expect(find.widgetWithText(HerdrCliRow, _m1.name), findsOneWidget);
        expect(find.widgetWithText(HerdrCliRow, _m2.name), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(HerdrChip),
            matching: find.text('LIVE'),
          ),
          findsNWidgets(2),
        );
        final footer = find.byType(HerdrFooterBar);
        expect(
          tester.widget<HerdrFooterBar>(footer).actions.map((action) {
            return switch (action) {
              HerdrSecondaryButton(:final label) => label,
              HerdrPrimaryButton(:final label) => label,
              _ => throw StateError('Unexpected Hosts footer action'),
            };
          }),
          ['MANAGE HOSTS', 'SSH KEYS', '+ ADD HOST'],
        );
        expect(
          tester.widget<HerdrFooterBar>(footer).actions.last,
          isA<HerdrPrimaryButton>(),
        );
        await _tapNav(tester, find.byType(HerdrPopoverButton));
        expect(find.byType(HerdrTopSheet), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsNothing);
        _expectAppPages(tester, ['/hosts']);

        await _tapNav(tester, find.text(_m1.name));
        _expectAppPages(tester, ['/hosts', '/feed']);
        expectHeader(tester, _m1.name, back: true);
        final store = _mountedFeed(tester).sessionStore;
        await _scopeWsViaUi(tester, '1:api');
        expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
        expect(find.byType(HerdrWorkspaceTitle), findsOneWidget);
        await _backNav(tester, system: true);
        _expectAppPages(tester, ['/hosts', '/feed']);
        expectHeader(tester, _m1.name, back: true);
        await _backNav(tester, system: true);

        await _tapNav(tester, find.text('All Live Hosts (2)'));
        expectHeader(tester, 'ALL HOSTS', back: true);
        expect(store.activeHostScope, isNull);
        expect(store.scopedWorkspaceKey, isNull);
        if (resolveFeedLayoutMode(size) == FeedLayoutMode.tablet) {
          await _tapNav(tester, find.text('SPLIT 2'));
          expectHeader(tester, 'ALL HOSTS', back: true);
          await _backNav(tester, system: true);
        }

        await _backNav(tester, system: true);
        await _tapNav(tester, find.text(_m1.name));
        harness.holdSnapshotMachines.add(_m1.id);
        harness.emitConnectedSyncing(_m1.id);
        await tester.pumpAndSettle();
        expect(store.stateFor(_m1.id)!.syncPhase, SessionSyncPhase.syncing);
        expect(
          find.text('SYNCING LIVE SESSION · ${_m1.name}…'),
          findsOneWidget,
        );
        expectHeader(tester, _m1.name, back: true);

        harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
        await tester.pumpAndSettle();
        expect(store.stateFor(_m1.id)!.syncPhase, SessionSyncPhase.stale);
        expect(
          find.textContaining('OFFLINE — STALE SNAPSHOT · ${_m1.name}'),
          findsOneWidget,
        );
        expectHeader(tester, _m1.name, back: true);
      });
    }
  }

  for (final system in [false, true]) {
    for (final size in [layouts[0], layouts[2], layouts[3]]) {
      testWidgets('NAV-P8 terminal and feed back $size system=$system', (
        tester,
      ) async {
        await _setViewport(tester, size);
        await _launchNavP8(tester, initialRoute: '/feed?host=${_m1.id}');
        _expectAppPages(tester, ['/hosts', '/feed']);
        final store = _mountedFeed(tester).sessionStore;
        final mode = resolveFeedLayoutMode(size);
        switch (mode) {
          case FeedLayoutMode.singleColumn:
            store.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
            await tester.pumpAndSettle();
          case FeedLayoutMode.landscapeSplit:
            await _tapNav(
              tester,
              find.bySemanticsLabel('Expand terminal full width'),
            );
          case FeedLayoutMode.tablet:
            await _tapNav(tester, find.text('SPLIT 2'));
        }
        final route = _appRoutes(tester).last;
        _expectAppPages(tester, [
          '/hosts',
          '/feed',
          '/feed/terminal/${mode.name}',
        ]);
        expect(route, isA<MaterialPageRoute<dynamic>>());
        expect(_appRoutes(tester)[1], isA<MaterialPageRoute<dynamic>>());
        expect(
          find.byType(FeedShellScreen, skipOffstage: false),
          findsOneWidget,
        );
        await _backNav(tester, system: system);
        _expectAppPages(tester, ['/hosts', '/feed']);
        expect(store.fullscreenPaneKey, isNull);
        expect(store.dualRightPaneKey, isNull);
        await _backNav(tester, system: system);
        _expectAppPages(tester, ['/hosts']);
        expect(find.byType(FeedShellScreen, skipOffstage: false), findsNothing);
      });
    }

    testWidgets(
      'NAV-P8 management, details, form and keys back system=$system',
      (tester) async {
        await _setViewport(tester, layouts.first);
        await _launchNavP8(tester, initialRoute: '/hosts/manage');
        _expectAppPages(tester, ['/hosts', '/hosts/manage']);
        await _tapNav(tester, find.text(_m1.name));
        _expectAppPages(tester, [
          '/hosts',
          '/hosts/manage',
          '/hosts/${_m1.id}',
        ]);
        await _tapNav(tester, find.text('EDIT PROFILE'));
        expect(find.byType(MachineFormScreen), findsOneWidget);
        await _backNav(tester, system: system);
        expect(find.byType(MachineDiagnosticsScreen), findsOneWidget);
        await _backNav(tester, system: system);
        _expectAppPages(tester, ['/hosts', '/hosts/manage']);
        await _backNav(tester, system: system);
        _expectAppPages(tester, ['/hosts']);
        await _tapNav(tester, find.text('SSH KEYS'));
        _expectAppPages(tester, ['/hosts', '/keys']);
        await _backNav(tester, system: system);
        _expectAppPages(tester, ['/hosts']);

        await _tapNav(tester, find.text('All Live Hosts (2)'));
        await _openHostsFromFeed(tester);
        _expectAppPages(tester, ['/hosts', '/hosts/manage']);
        await _backNav(tester, system: system);
        _expectAppPages(tester, ['/hosts']);
      },
    );
  }

  testWidgets('NAV-P8 roots yield to the platform and stay in the navigator', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    final gate = Completer<TransportPoolController>();
    final loading = _FeedTestHarness(machines: []);
    addTearDown(loading.dispose);
    await tester.pumpWidget(
      MyApp(
        transportPoolFactory: () => gate.future,
        machineRepository: loading.machineRepo,
        knownHostRepository: loading.knownHostRepo,
      ),
    );
    await _expectPlatformBackFromRoot(tester, '/');
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete(loading.pool);
    await tester.pump();
    await tester.pumpWidget(
      MyApp(
        transportPoolFactory: () async => throw StateError('Boot failure'),
        machineRepository: loading.machineRepo,
        knownHostRepository: loading.knownHostRepo,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Failed to initialize host storage'), findsOneWidget);
    await _expectPlatformBackFromRoot(tester, '/');
    await tester.pumpWidget(const SizedBox.shrink());
    await _launchNavP8(tester, machines: []);
    await _expectPlatformBackFromRoot(tester, '/hosts/manage');
    await tester.pumpWidget(const SizedBox.shrink());
    await _launchNavP8(tester, machines: [_m1], locked: true);
    await _expectPlatformBackFromRoot(tester, '/hosts/manage');
    await tester.pumpWidget(const SizedBox.shrink());
    await _launchNavP8(tester, machines: [_m1]);
    expect(find.textContaining('All Live Hosts'), findsNothing);
    await _expectPlatformBackFromRoot(tester, '/hosts');
  });

  for (final (initial, screen) in [
    ('/hosts/${_m1.id}', MachineDiagnosticsScreen),
    ('/hosts/${_m1.id}/edit', MachineFormScreen),
    ('/hosts/new', MachineFormScreen),
    ('/keys', KeysListScreen),
  ]) {
    testWidgets('NAV #54 initial $initial opens above recovery', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      await _launchNavP8(
        tester,
        machines: [_m1],
        locked: true,
        initialRoute: initial,
      );
      _expectAppPages(tester, ['/hosts/manage', initial]);
      expect(find.byType(screen), findsOneWidget);

      await _backNav(tester, system: true);
      _expectAppPages(tester, ['/hosts/manage']);
      expect(find.byType(MachinesScreen), findsOneWidget);
    });
  }

  for (final initial in [
    '/hosts/manage',
    '/hosts',
    '/machines',
    '/unknown-route',
    '/hosts/not-a-uuid',
    '/keys/extra/path',
  ]) {
    testWidgets('NAV #54 initial $initial leaves a single recovery page', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      await _launchNavP8(tester, machines: [], initialRoute: initial);
      await _expectPlatformBackFromRoot(tester, '/hosts/manage');
      expect(find.byType(MachinesScreen), findsOneWidget);
    });
  }

  for (final path in [
    '/machines',
    '/unknown-route',
    '/hosts/not-a-uuid',
    '/hosts/manage/edit',
  ]) {
    testWidgets('NAV #54 unknown named route $path opens management', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      await _launchNavP8(tester);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(navigator.pushNamed<void>(path));
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts', '/hosts/manage']);
      expect(find.byType(MachinesScreen), findsOneWidget);
    });
  }

  testWidgets('NAV-P8 Hosts pushed during boot shows the placeholder', (
    tester,
  ) async {
    final gate = Completer<TransportPoolController>();
    final harness = _FeedTestHarness(machines: [_m1]);
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      MyApp(
        transportPoolFactory: () => gate.future,
        machineRepository: harness.machineRepo,
        knownHostRepository: harness.knownHostRepo,
      ),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.pushNamed<void>('/hosts'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    _expectAppPages(tester, ['/', '/hosts']);
    expect(_appRoutes(tester).last.isCurrent, isTrue);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(HostsScreen), findsNothing);
    expect(tester.takeException(), isNull);

    gate.complete(harness.pool);
    await tester.pumpAndSettle();
    _expectAppPages(tester, ['/hosts']);
    expect(find.byType(HostsScreen), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('NAV-P8 system back keeps a form mounted during a save', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    final harness = await _launchNavP8(tester);
    await _tapNav(tester, find.text('+ ADD HOST'));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'New host');
    await tester.enterText(fields.at(1), 'new.tail91a.ts.net');
    await tester.enterText(fields.at(2), 'alexis');
    await _tapNav(tester, find.byType(HerdrSwitch));
    final release = Completer<void>();
    unawaited(harness.storeLock.run(() => release.future));
    try {
      final save = find.text('SAVE');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pump();
      final formRoute = _appRoutes(tester).last;
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(_appRoutes(tester).last, same(formRoute));
      expect(find.byType(MachineFormScreen), findsOneWidget);
    } finally {
      release.complete();
    }
    await tester.pumpAndSettle();
    _expectAppPages(tester, ['/hosts']);
    expect(find.text('New host'), findsOneWidget);
  });

  for (final trust in [false, true]) {
    testWidgets('NAV-P8 Hosts keeps its route after TOFU trust=$trust', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester);
      final root = _appRoutes(tester).single;
      final challenge = HostKeyChallenge(
        correlationId: _m2.id,
        handshakeId: 7,
        hostPortKey: _m2.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp2,
        isMismatch: false,
      );
      harness.emitTransportPhase(
        _m2.id,
        ConnectionPhase.awaitingHostKey,
        hostKeyChallenge: challenge,
      );
      harness.gateway.emit(challenge);
      await tester.pumpAndSettle();
      expect(find.byType(HerdrModalDialog), findsNothing);
      await _tapNav(tester, find.widgetWithText(HerdrCliRow, _m2.name));
      expect(find.text('Trust "${_m2.name}"?'), findsOneWidget);
      await _tapNav(tester, find.text(trust ? 'Trust & Connect' : 'Cancel'));
      expect(_appRoutes(tester), [root]);
      final response = harness.gateway.sentCommands
          .whereType<RespondHostKey>()
          .single;
      expect(response.trust, trust);
      expect(response.handshakeId, 7);
    });
  }

  testWidgets('NAV-P8 a mixed auth-store block keeps the edit caller', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    final passwordHost = _m1.copyWith(
      host: 'ssh.example.net',
      authMode: AuthMode.password,
      rememberPassword: true,
      autoConnect: true,
    );
    final harness = await _launchNavP8(tester, machines: [passwordHost, _m2]);
    await _tapNav(tester, find.text('MANAGE HOSTS'));
    await _tapNav(tester, find.text(_m1.name));
    final details = _appRoutes(tester).last;
    await _tapNav(tester, find.text('EDIT PROFILE'));
    await tester.enterText(find.byType(TextFormField).first, 'Edited host');
    harness.kvStore.setRawValue(credentialsStorageKey, '{');
    await _tapNav(tester, find.text('SAVE'));
    _expectAppPages(tester, ['/hosts', '/hosts/manage', '/hosts/${_m1.id}']);
    expect(_appRoutes(tester).last, same(details));
    expect(
      (await harness.machineRepo.load()).machines.first.name,
      'Edited host',
    );
  });

  testWidgets(
    'NAV-P8 rotating with triage preserves its route and terminal state',
    (tester) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester, initialRoute: '/feed');
      final store = _mountedFeed(tester).sessionStore;
      final key = PaneKey(_m1.id, 'pane-1');
      store.openFullscreenPane(key);
      await tester.pumpAndSettle();

      await _backGesture(tester, 'startBackGesture', startGesture);
      expect(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .userGestureInProgress,
        isTrue,
      );
      await _backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(store.fullscreenPaneKey, key);

      await _tapNav(tester, find.byType(HerdrPopoverButton));
      final sheet = _appRoutes(tester).last;
      for (final (size, mode) in [
        (layouts[2], FeedLayoutMode.landscapeSplit),
        (layouts[0], FeedLayoutMode.singleColumn),
      ]) {
        final previous = _appRoutes(tester)[2];
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        _expectAppPages(tester, [
          '/hosts',
          '/feed',
          '/feed/terminal/${mode.name}',
        ]);
        expect(_appRoutes(tester).last, same(sheet));
        expect(_appRoutes(tester)[2], isNot(same(previous)));
      }

      tester.view.physicalSize = layouts[3];
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts', '/feed']);
      expect(_appRoutes(tester).last, same(sheet));
      tester.view.physicalSize = layouts[0];
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts', '/feed']);
      expect(_appRoutes(tester).last, same(sheet));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      _expectAppPages(tester, [
        '/hosts',
        '/feed',
        '/feed/terminal/singleColumn',
      ]);
      expect(store.fullscreenPaneKey, key);

      await _tapNav(tester, find.byType(HerdrPopoverButton));
      final secondSheet = _appRoutes(tester).last;
      harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
      await tester.pumpAndSettle();
      expect(_appRoutes(tester).last, same(secondSheet));
      _expectAppPages(tester, ['/hosts', '/feed']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts', '/feed']);
    },
  );

  testWidgets('NAV-P8 rotating waits for a terminal push to settle', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    await _launchNavP8(tester, initialRoute: '/feed');
    final key = PaneKey(_m1.id, 'pane-1');
    final store = _mountedFeed(tester).sessionStore;
    store.openFullscreenPane(key);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final portrait = _appRoutes(tester).last as TransitionRoute<dynamic>;
    expect(portrait.animation!.status, AnimationStatus.forward);
    tester.view.physicalSize = layouts[2];
    await tester.pump();
    expect(_appRoutes(tester).last, same(portrait));
    await tester.pumpAndSettle();
    _expectAppPages(tester, [
      '/hosts',
      '/feed',
      '/feed/terminal/landscapeSplit',
    ]);
    expect(store.focusedDetailPaneKey, key);
  });

  testWidgets(
    'NAV-P8 storage reset survives back interrupting a terminal push',
    (tester) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester, initialRoute: '/feed');
      final feed = _mountedFeed(tester);
      feed.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final terminal = _appRoutes(tester).last as TransitionRoute<dynamic>;
      expect(terminal.animation!.status, AnimationStatus.forward);
      harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
          PlatformException(code: 'locked');
      await feed.machineController.reloadStores(connectAuto: false);
      await tester.pump();
      expect(_appRoutes(tester).last, same(terminal));
      await _backNav(tester, system: true);
      _expectAppPages(tester, ['/hosts/manage']);
    },
  );

  testWidgets(
    'NAV-P8 Retry Read reparents management without sliding forward',
    (tester) async {
      await _setViewport(tester, layouts.first);
      final machines = [
        _m1,
        for (var i = 0; i < 12; i++)
          _machine(
            id: '44444444-4444-4444-8444-${i.toString().padLeft(12, '0')}',
            name: 'Host $i',
            host: 'host$i.example.net',
          ),
      ];
      final harness = await _launchNavP8(
        tester,
        machines: machines,
        locked: true,
      );
      _expectAppPages(tester, ['/hosts/manage']);
      expect(find.byType(HerdrBackButton), findsNothing);
      final old = _appRoutes(tester).single;
      final list = find.byKey(
        const PageStorageKey<String>('manage_hosts_scroll'),
      );
      final scrollable = find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first;
      ScrollPosition position() =>
          tester.state<ScrollableState>(scrollable).position;
      position().jumpTo(32);
      await tester.pump();
      harness.kvStore.simulatedKeyReadErrors.clear();
      await tester.tap(find.text('Retry Read').first);
      await tester.pump();
      await tester.pump();
      _expectAppPages(tester, ['/hosts', '/hosts/manage']);
      final rebuilt = _appRoutes(tester).last as TransitionRoute<dynamic>;
      expect(rebuilt, isNot(same(old)));
      expect(rebuilt.transitionDuration, Duration.zero);
      expect(rebuilt.animation!.isCompleted, isTrue);
      expect(rebuilt.reverseTransitionDuration, greaterThan(Duration.zero));
      expect(position().pixels, 32);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(rebuilt.animation!.status, AnimationStatus.reverse);
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts']);
    },
  );

  for (final commit in [false, true]) {
    testWidgets('NAV-P8 defers a terminal security challenge commit=$commit', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester, initialRoute: '/feed');
      final feed = _mountedFeed(tester);
      feed.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
      await tester.pumpAndSettle();
      final terminal = _appRoutes(tester).last;
      await _backGesture(tester, 'startBackGesture', startGesture);
      feed.machineController.connectInteractive(_m2);
      harness.gateway.emitState(
        MachineTransportState(
          machineId: _m2.id,
          phase: ConnectionPhase.awaitingHostKey,
          hostKeyChallenge: HostKeyChallenge(
            correlationId: _m2.id,
            handshakeId: 7,
            hostPortKey: _m2.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp2,
            isMismatch: true,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(HerdrModalDialog), findsNothing);
      await _backGesture(
        tester,
        commit ? 'commitBackGesture' : 'cancelBackGesture',
      );
      await tester.pumpAndSettle();
      expect(find.text('Remote Host Key Changed!'), findsOneWidget);
      expect(
        _appRoutes(tester),
        commit ? isNot(contains(terminal)) : contains(terminal),
      );
      final prompt = _appRoutes(tester).last;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_appRoutes(tester).last, same(prompt));
    });
  }

  testWidgets('NAV-P8 same-host reentry keeps feed controls', (tester) async {
    await _setViewport(tester, layouts.first);
    await _launchNavP8(tester);
    await _tapNav(tester, find.text(_m1.name));
    final store = _mountedFeed(tester).sessionStore;
    final key = PaneKey(_m1.id, 'pane-1');
    store.expandPane(key);
    await tester.pumpAndSettle();
    await _backNav(tester, system: true);
    await _tapNav(tester, find.text(_m1.name));
    expect(_mountedFeed(tester).sessionStore, same(store));
    expect(store.expandedPaneKeys, contains(key));
    store.setEntityView(FeedEntityView.shells);
    await tester.pumpAndSettle();
    await _backNav(tester, system: true);
    await _tapNav(tester, find.text(_m1.name));
    expect(store.activeEntityView, FeedEntityView.shells);
    await _backNav(tester, system: true);
    await _tapNav(tester, find.text('MANAGE HOSTS'));
    await _tapNav(tester, find.byType(HerdrPopoverButton));
    await _tapNav(tester, find.text('MANAGE HOSTS'));
    _expectAppPages(tester, ['/hosts', '/hosts/manage']);
    expect(find.byType(HerdrTopSheet), findsNothing);
    await _backNav(tester, system: true);
    _expectAppPages(tester, ['/hosts']);
  });

  testWidgets('NAV-P8 streams and previews pause under Host Details', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    final harness = await _launchNavP8(tester);
    final onCommand = harness.gateway.onCommand;
    harness.gateway.onCommand = (command, gateway) {
      onCommand?.call(command, gateway);
      if (command is OpenPaneSubscription) {
        gateway.emit(
          PaneSubscriptionOpenResult(
            callId: command.callId,
            machineId: command.machineId,
            connectionGeneration: 1,
            streamGeneration: command.streamGeneration,
          ),
        );
        unawaited(
          Future<void>.delayed(Duration.zero, () {
            gateway.emit(
              PaneSubscriptionEventNotification(
                PaneSubscriptionStarted(
                  machineId: command.machineId,
                  connectionGeneration: 1,
                  streamGeneration: command.streamGeneration,
                ),
              ),
            );
          }),
        );
      } else if (command is ReadPaneOutput) {
        gateway.emit(
          PaneReadResponse(
            callId: command.callId,
            machineId: command.machineId,
            result: PaneReadResult(
              paneId: command.paneId,
              workspaceId: 'ws-1',
              tabId: 'tab-1',
              source: command.source,
              format: command.format,
              text: 'recent output',
              revision: 1,
              truncated: false,
            ),
          ),
        );
      }
    };
    await _tapNav(tester, find.text(_m1.name));
    final feed = _mountedFeed(tester);
    final key = PaneKey(_m1.id, 'pane-1');
    feed.sessionStore.expandPane(key);
    await tester.pumpAndSettle();
    feed.sessionStore.openFullscreenPane(key);
    await tester.pumpAndSettle();
    final coordinator = feed.paneStreamCoordinator!;
    expect(coordinator.slotStateFor(key).isLive, isTrue);
    await expectRenderedTerminalText(tester, 'recent output');
    harness.gateway.sentCommands.clear();
    await tester.pump(const Duration(seconds: 3));
    expect(
      harness.gateway.sentCommands.whereType<ReadPaneOutput>().map(
        (c) => c.paneId,
      ),
      contains(key.paneId),
    );
    expect(
      harness.gateway.sentCommands.whereType<ClosePaneSubscription>(),
      isEmpty,
    );
    final terminal = _appRoutes(tester).last;
    harness.gateway.sentCommands.clear();
    feed.onOpenDiagnostics!(_m1);
    await tester.pumpAndSettle();
    _expectAppPages(tester, [
      '/hosts',
      '/feed',
      '/feed/terminal/singleColumn',
      '/hosts/${_m1.id}',
    ]);
    expect(coordinator.slotStateFor(key).isLive, isFalse);
    expect(
      harness.gateway.sentCommands.whereType<ClosePaneSubscription>(),
      isNotEmpty,
    );
    harness.gateway.sentCommands.clear();
    await tester.pump(const Duration(seconds: 3));
    expect(harness.gateway.sentCommands.whereType<ReadPaneOutput>(), isEmpty);
    expect(
      harness.gateway.sentCommands.whereType<OpenPaneSubscription>(),
      isEmpty,
    );

    await _backNav(tester, system: true);
    expect(_appRoutes(tester).last, same(terminal));
    expect(feed.sessionStore.fullscreenPaneKey, key);
    expect(coordinator.slotStateFor(key).isLive, isTrue);
    expect(
      harness.gateway.sentCommands.whereType<OpenPaneSubscription>(),
      isNotEmpty,
    );
    harness.gateway.sentCommands.clear();
    await tester.pump(const Duration(seconds: 3));
    expect(
      harness.gateway.sentCommands.whereType<ReadPaneOutput>().map(
        (c) => c.paneId,
      ),
      contains(key.paneId),
    );
    harness.gateway.sentCommands.clear();
    await _backNav(tester, system: true);
    await _backNav(tester, system: true);
    _expectAppPages(tester, ['/hosts']);
    expect(coordinator.slotStateFor(key).isLive, isFalse);
    expect(
      harness.gateway.sentCommands.whereType<ClosePaneSubscription>(),
      isNotEmpty,
    );
    harness.gateway.sentCommands.clear();
    await tester.pump(const Duration(seconds: 3));
    expect(harness.gateway.sentCommands.whereType<ReadPaneOutput>(), isEmpty);
    expect(
      harness.gateway.sentCommands.whereType<OpenPaneSubscription>(),
      isEmpty,
    );
  });

  testWidgets(
    'NAV-P8 tapping either Fullscreen counter leaves the route open',
    (tester) async {
      await _setViewport(tester, layouts.first);
      await _launchNavP8(tester, initialRoute: '/feed?host=${_m1.id}');
      final store = _mountedFeed(tester).sessionStore;
      for (final (view, paneId, label) in [
        (FeedEntityView.agents, 'pane-1', 'AGENT 1/4'),
        (FeedEntityView.shells, 'pane-5', 'SHELL 1/1'),
      ]) {
        final pane = PaneKey(_m1.id, paneId);
        store.setEntityView(view);
        store.openFullscreenPane(pane);
        await tester.pumpAndSettle();
        _expectAppPages(tester, [
          '/hosts',
          '/feed',
          '/feed/terminal/singleColumn',
        ]);
        final routes = _appRoutes(tester).toList();
        final counter = find.text(label);
        expect(counter, findsOneWidget);
        await _tapNav(tester, counter);
        expect(_appRoutes(tester), routes);
        expect(find.byType(HerdrTopSheet), findsNothing);
        expect(store.activeEntityView, view);
        expect(store.fullscreenPaneKey, pane);
        expect(counter, findsOneWidget);
        await _backNav(tester, system: true);
      }
    },
  );

  testWidgets('NAV-P8 all saved hosts blocked preserves draft AUTH-CHECK', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    final harness = await _launchNavP8(
      tester,
      machines: [
        _m1.copyWith(authMode: AuthMode.password, rememberPassword: true),
      ],
    );
    await _tapNav(tester, find.text('+ ADD HOST'));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Draft host');
    await tester.enterText(fields.at(1), 'draft.example.net');
    await tester.enterText(fields.at(2), 'alexis');
    final testConnection = find.text('TEST CONNECTION');
    await tester.ensureVisible(testConnection);
    await tester.tap(testConnection);
    await tester.pump();
    final probe = harness.gateway.sentCommands
        .whereType<TestConnection>()
        .single;
    harness.gateway.emit(
      AuthCheckRequired(
        correlationId: probe.probeId,
        handshakeId: probe.handshakeId,
        authUrl: 'https://login.tailscale.com/a/test',
        startedAt: harness.nowFn(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Tailnet Re-authentication Required'), findsOneWidget);
    final form = tester
        .widget<MachineFormScreen>(find.byType(MachineFormScreen))
        .controller;
    harness.kvStore.setRawValue(credentialsStorageKey, '{');
    await form.reloadStores(connectAuto: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    _expectAppPages(tester, ['/hosts/manage', '/hosts/new']);
    expect(find.text('Tailnet Re-authentication Required'), findsOneWidget);
    expect(
      harness.gateway.sentCommands.whereType<CancelTestConnection>(),
      isEmpty,
    );
    await _tapNav(tester, find.text('Cancel'));
    expect(
      harness.gateway.sentCommands.whereType<CancelTestConnection>(),
      hasLength(1),
    );
  });

  testWidgets('NAV-P8 Host Details OPEN FEED reuses the covered shell', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    await _launchNavP8(tester, initialRoute: '/feed');
    final feed = _mountedFeed(tester);
    final route = _appRoutes(tester).last;
    feed.onOpenDiagnostics!(_m2);
    await tester.pumpAndSettle();
    expect(find.byType(MachineDiagnosticsScreen), findsOneWidget);
    await _tapNav(tester, find.text('OPEN FEED'));
    _expectAppPages(tester, ['/hosts', '/feed']);
    expect(_appRoutes(tester).last, same(route));
    expect(_mountedFeed(tester).sessionStore.activeHostScope, _m2.id);
    expect(find.byType(FeedShellScreen, skipOffstage: false), findsOneWidget);
  });

  testWidgets(
    'NAV-P8 Hosts refresh includes a connected host with sync error',
    (tester) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester, machines: [_m1, _m2, _m3]);
      await _tapNav(tester, find.text(_m1.name));
      final store = _mountedFeed(tester).sessionStore;
      expect(store.activeHostScope, _m1.id);
      harness.nextSnapshots.remove(_m2.id);
      harness.emitConnectedSyncing(_m2.id);
      for (final seconds in [1, 2, 4]) {
        await tester.pump();
        await tester.pump(Duration(seconds: seconds));
      }
      await tester.pumpAndSettle();
      expect(store.stateFor(_m2.id)!.syncPhase, SessionSyncPhase.syncError);
      await _backNav(tester, system: true);

      harness.nextSnapshots[_m2.id] = _sampleM2Snapshot();
      harness.gateway.sentCommands.clear();
      await tester.fling(
        find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ),
        const Offset(0, 400),
        1000,
      );
      await tester.pumpAndSettle();
      expect(
        harness.gateway.sentCommands
            .whereType<FetchSessionSnapshot>()
            .map((command) => command.machineId)
            .toSet(),
        {_m1.id, _m2.id},
      );
    },
  );

  testWidgets(
    'NAV-P8 only a Hosts row opens background auth and a storage block cancels it',
    (tester) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester, machines: [_m1]);
      final controller = tester
          .widget<HostsScreen>(find.byType(HostsScreen))
          .machineController;
      harness.emitTransportPhase(
        _m1.id,
        ConnectionPhase.awaitingAuthCheck,
        authCheck: AuthCheckState(
          handshakeId: 7,
          authUrl: 'https://login.tailscale.com/a/test',
          startedAt: harness.nowFn(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HerdrModalDialog), findsNothing);
      await _tapNav(tester, find.widgetWithText(HerdrCliRow, _m1.name));
      expect(find.text('Tailnet Re-authentication Required'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Tailnet Re-authentication Required'), findsOneWidget);

      harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
          PlatformException(code: 'locked');
      await controller.reloadStores(connectAuto: false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(HerdrModalDialog), findsNothing);
      expect(
        harness.gateway.sentCommands.whereType<CancelAuthCheck>(),
        hasLength(1),
      );
      _expectAppPages(tester, ['/hosts/manage']);
    },
  );

  for (final commit in [false, true]) {
    testWidgets('NAV-P8 defers a Host Details challenge commit=$commit', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      final harness = await _launchNavP8(tester, initialRoute: '/feed');
      final feed = _mountedFeed(tester);
      harness.emitTransportPhase(_m2.id, ConnectionPhase.disconnected);
      feed.onOpenDiagnostics!(_m2);
      await tester.pumpAndSettle();
      await _tapNav(tester, find.text('CONNECT'));
      await _backGesture(tester, 'startBackGesture', startGesture);
      harness.emitTransportPhase(
        _m2.id,
        ConnectionPhase.awaitingHostKey,
        hostKeyChallenge: HostKeyChallenge(
          correlationId: _m2.id,
          handshakeId: 7,
          hostPortKey: _m2.hostPortKey,
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp2,
          isMismatch: true,
        ),
      );
      await tester.pump();
      expect(find.byType(HerdrModalDialog), findsNothing);
      await _backGesture(
        tester,
        commit ? 'commitBackGesture' : 'cancelBackGesture',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Remote Host Key Changed!'),
        commit ? findsNothing : findsOneWidget,
      );
      _expectAppPages(tester, [
        '/hosts',
        '/feed',
        if (!commit) '/hosts/${_m2.id}',
      ]);
    });
  }

  for (final fromMachines in [false, true]) {
    for (final size in [layouts[0], layouts[2]]) {
      testWidgets(
        'NAV-P8 triage enters the host feed $size machines=$fromMachines',
        (tester) async {
          await _setViewport(tester, size);
          final harness = await _launchNavP8(
            tester,
            initialRoute: fromMachines ? '/hosts/manage' : null,
          );
          await _tapNav(tester, find.byType(HerdrPopoverButton));
          final sheet = find.byType(HerdrTopSheet);
          await _tapNav(
            tester,
            find.descendant(of: sheet, matching: find.text('claude-1')).first,
          );
          _expectAppPages(tester, [
            '/hosts',
            '/feed',
            if (size == layouts.first) '/feed/terminal/singleColumn',
          ]);
          final store = _mountedFeed(tester).sessionStore;
          expect(store.activeHostScope, _m1.id);
          if (size != layouts.first) return;

          harness.emitTransportPhase(_m2.id, ConnectionPhase.disconnected);
          await tester.pumpAndSettle();
          await _tapNav(tester, find.byType(HerdrPopoverButton));
          await _tapNav(
            tester,
            find.descendant(
              of: sheet,
              matching: find.widgetWithText(HerdrCliRow, _m2.name),
            ),
          );
          _expectAppPages(tester, ['/hosts', '/feed']);
          expect(store.activeHostScope, _m2.id);
          expect(store.fullscreenPaneKey, isNull);
          expectHeader(tester, _m2.name, back: true);
        },
      );
    }
  }

  for (final size in [layouts[0], layouts[2], layouts[3]]) {
    testWidgets('NAV-P8 live triage keeps the current terminal mode $size', (
      tester,
    ) async {
      await _setViewport(tester, size);
      await _launchNavP8(tester, initialRoute: '/feed');
      final store = _mountedFeed(tester).sessionStore;
      final mode = resolveFeedLayoutMode(size);
      final left = PaneKey(_m1.id, 'pane-1');
      final selected = PaneKey(_m2.id, 'pane-m2-1');
      switch (mode) {
        case FeedLayoutMode.singleColumn:
          store.openFullscreenPane(left);
          await tester.pumpAndSettle();
        case FeedLayoutMode.landscapeSplit:
          await _tapNav(
            tester,
            find.bySemanticsLabel('Expand terminal full width'),
          );
        case FeedLayoutMode.tablet:
          store.setFocusedDetailPane(left);
          await tester.pumpAndSettle();
          await _tapNav(tester, find.text('SPLIT 2'));
      }
      final old = _appRoutes(tester).last;
      final leftHeader = find.byWidgetPredicate(
        (widget) => widget is FeedStageHeader && widget.agent.key == left,
      );
      final leftElement = mode == FeedLayoutMode.tablet
          ? tester.element(leftHeader)
          : null;
      await _tapNav(tester, find.byType(HerdrPopoverButton));
      await _tapNav(
        tester,
        find
            .descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text('codex-deploy'),
            )
            .first,
      );
      _expectAppPages(tester, [
        '/hosts',
        '/feed',
        '/feed/terminal/${mode.name}',
      ]);
      expect(store.activeHostScope, _m2.id);
      if (mode == FeedLayoutMode.tablet) {
        expect(_appRoutes(tester).last, same(old));
        expect(tester.element(leftHeader), same(leftElement));
        expect(store.focusedDetailPaneKey, left);
        expect(store.dualRightPaneKey, selected);
      } else {
        expect(_appRoutes(tester).last, isNot(same(old)));
        expect(
          mode == FeedLayoutMode.singleColumn
              ? store.fullscreenPaneKey
              : store.focusedDetailPaneKey,
          selected,
        );
      }
    });
  }

  const motionSettings = {
    'both flags off': FakeAccessibilityFeatures(),
    'reduceMotion only': FakeAccessibilityFeatures(reduceMotion: true),
    'disableAnimations only': FakeAccessibilityFeatures(
      disableAnimations: true,
    ),
  };
  for (final entry in motionSettings.entries) {
    testWidgets('NAV-F55 page push and ordinary back with ${entry.key}', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await _setViewport(tester, layouts.first);
      final dispatcher = tester.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue = entry.value;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await _launchNavP8(tester, initialRoute: '/feed');
      final instant = entry.value.disableAnimations || entry.value.reduceMotion;
      final expectedDuration = instant ? Duration.zero : isNot(Duration.zero);
      final feed = _appRoutes(tester).last as TransitionRoute<dynamic>;
      _mountedFeed(tester).sessionStore
          .openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final terminal = _appRoutes(tester).last as TransitionRoute<dynamic>;
      expect(terminal, isNot(same(feed)));
      expect(terminal.animation!.value, instant ? 1.0 : inExclusiveRange(0, 1));
      expect(feed.transitionDuration, expectedDuration);
      expect(feed.reverseTransitionDuration, expectedDuration);
      expect(terminal.transitionDuration, expectedDuration);
      expect(terminal.reverseTransitionDuration, expectedDuration);
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(terminal.animation!.value, instant ? 0.0 : inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      _expectAppPages(tester, ['/hosts', '/feed']);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'NAV-F55 mounted accordion follows motion settings in $brightness',
      (tester) async {
        await _setViewport(tester, layouts.first);
        final dispatcher = tester.platformDispatcher;
        dispatcher.platformBrightnessTestValue = brightness;
        addTearDown(dispatcher.clearPlatformBrightnessTestValue);
        dispatcher.accessibilityFeaturesTestValue = motionSettings.values.first;
        addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
        await _launchNavP8(tester, initialRoute: '/feed');
        _mountedFeed(tester).sessionStore.expandPane(PaneKey(_m1.id, 'pane-1'));
        await tester.pumpAndSettle();
        final accordion = find.byType(AnimatedSize);
        final terminal = find.byType(PaneTerminal);
        final element = tester.element(terminal);

        for (final entry in motionSettings.entries) {
          dispatcher.accessibilityFeaturesTestValue = entry.value;
          await tester.pump();
          final instant =
              entry.value.disableAnimations || entry.value.reduceMotion;
          expect(tester.element(terminal), same(element));
          expect(accordion, instant ? findsNothing : findsOneWidget);
        }

        dispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures();
        await tester.pump();
        expect(
          tester.widget<AnimatedSize>(accordion).duration,
          const Duration(milliseconds: 180),
        );
      },
    );
  }

  testWidgets('NAV-F55 a live setting change skips the old entity view fade', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    final dispatcher = tester.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = motionSettings.values.first;
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await _launchNavP8(tester, initialRoute: '/feed');
    final agents = find.byKey(const ValueKey<String>('feed_list_agents_view'));
    final shells = find.byKey(const ValueKey<String>('feed_list_shells_view'));
    expect(agents, findsOneWidget);

    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      reduceMotion: true,
    );
    await tester.pumpAndSettle();
    _mountedFeed(tester).sessionStore.setEntityView(FeedEntityView.shells);
    await tester.pump();
    expect(agents, findsNothing);
    expect(shells, findsOneWidget);
  });

  const entitySwitchViewports = {
    'portrait': Size(390, 780),
    'landscape': Size(844, 390),
    'tablet': Size(1024, 768),
    'folded landscape': Size(844, 140),
  };
  for (final viewport in entitySwitchViewports.entries) {
    for (final brightness in Brightness.values) {
      for (final motion in motionSettings.entries) {
        testWidgets(
          '${viewport.key == 'folded landscape' ? 'NAV-F73' : 'NAV-F69'} '
          '${viewport.key} entity switch in ${brightness.name} with ${motion.key}',
          (tester) async {
            await _setViewport(tester, viewport.value);
            final dispatcher = tester.platformDispatcher;
            dispatcher.accessibilityFeaturesTestValue = motion.value;
            addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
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

            final agent = find.widgetWithText(HerdrAgentRow, 'claude-1');
            final shell = find.widgetWithText(HerdrAgentRow, 'zsh');
            final bar = find.byType(HerdrEntitySwitchBar);
            final underline = find.descendant(
              of: bar,
              matching: find.byType(FractionallySizedBox),
            );
            final start = tester.getTopLeft(underline).dx;
            final travel = tester.getSize(bar).width / 2;
            final folded = viewport.key == 'folded landscape';
            final barElement = tester.element(bar);
            if (folded) {
              expect(
                find.ancestor(of: bar, matching: find.byType(Scrollable)),
                findsOneWidget,
              );
            }
            double opacityOf(Finder row) {
              final fade = find
                  .ancestor(
                    of: row,
                    matching: find.byWidgetPredicate(
                      (widget) =>
                          widget is FadeTransition ||
                          widget is SliverFadeTransition,
                    ),
                  )
                  .evaluate()
                  .firstOrNull
                  ?.widget;
              return switch (fade) {
                FadeTransition(:final opacity) ||
                SliverFadeTransition(:final opacity) => opacity.value,
                _ => 1.0,
              };
            }

            expect(agent, findsOneWidget);
            expect(shell, findsNothing);
            await tester.tap(find.text('SHELLS (1)'));
            await tester.pump();

            if (viewport.key != 'portrait') {
              expect(
                harness.sessionStore.focusedDetailPaneKey,
                PaneKey(_m1.id, 'pane-5'),
              );
              expect(
                find.widgetWithText(FeedStageHeader, 'zsh'),
                findsOneWidget,
              );
            }

            final instant =
                motion.value.disableAnimations || motion.value.reduceMotion;
            if (instant) {
              expect(agent, findsNothing);
              expect(shell.hitTestable(), findsOneWidget);
              expect(opacityOf(shell), 1.0);
              expect(tester.getTopLeft(underline).dx, start + travel);
            } else {
              expect(agent, findsOneWidget);
              expect(shell, findsOneWidget);
              expect(opacityOf(agent), 1.0);
              expect(opacityOf(shell), 0.0);

              await tester.pump(const Duration(milliseconds: 70));
              expect(opacityOf(agent), inExclusiveRange(0.0, 1.0));
              final progress = Curves.easeOut.transform(0.5);
              expect(opacityOf(shell), closeTo(progress, 1e-6));
              expect(
                tester.getTopLeft(underline).dx,
                closeTo(start + travel * progress, 1e-6),
              );
              if (folded) {
                expect(tester.element(bar), same(barElement));
                expect(opacityOf(bar), 1.0);
              }
              expect(agent.hitTestable(), findsNothing);
              expect(shell.hitTestable(), findsOneWidget);

              await tester.pump(const Duration(milliseconds: 70));
              expect(opacityOf(shell), 1.0);
              await tester.pumpAndSettle();
            }

            expect(agent, findsNothing);
            expect(shell, findsOneWidget);

            if (!instant && viewport.key != 'portrait') {
              await tester.tap(find.text('AGENTS (4)'));
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 70));
              expect(opacityOf(agent), inExclusiveRange(0.0, 1.0));

              dispatcher.accessibilityFeaturesTestValue =
                  const FakeAccessibilityFeatures(reduceMotion: true);
              await tester.pump();
              expect(shell, findsNothing);
              expect(opacityOf(agent), 1.0);
              expect(tester.getTopLeft(underline).dx, start);
            }
          },
        );
      }
    }
  }

  testWidgets('NAV-F69 the rail keeps its shared scroll offset across views', (
    tester,
  ) async {
    await _setViewport(tester, const Size(844, 144));
    final harness = _FeedTestHarness(machines: [_m1]);
    addTearDown(harness.dispose);
    await harness.initialize();
    await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
    await tester.pumpWidget(
      _buildThemedApp(
        brightness: Brightness.light,
        home: FeedShellScreen(
          sessionStore: harness.sessionStore,
          machineController: harness.machineController,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final railScroll = find.descendant(
      of: find.byType(FeedSplitRail),
      matching: find.byType(Scrollable),
    );
    ScrollPosition position() =>
        tester.state<ScrollableState>(railScroll).position;
    const sharedOffset = 4.0;
    position().jumpTo(sharedOffset);
    await tester.pump();

    await tester.tap(find.text('SHELLS (1)'));
    await tester.pumpAndSettle();
    final shellMax = position().maxScrollExtent;
    expect(shellMax, greaterThan(sharedOffset));
    expect(position().pixels, sharedOffset);

    await tester.tap(find.text('AGENTS (4)'));
    await tester.pumpAndSettle();
    expect(position().maxScrollExtent, greaterThan(shellMax));
    position().jumpTo(shellMax + 10);
    await tester.pump();

    await tester.tap(find.text('SHELLS (1)'));
    await tester.pump();
    final shellList = find.ancestor(
      of: find.widgetWithText(HerdrAgentRow, 'zsh'),
      matching: find.byType(Scrollable),
    );
    expect(tester.state<ScrollableState>(shellList).position.pixels, shellMax);
    await tester.pumpAndSettle();

    await tester.tap(find.text('AGENTS (4)'));
    await tester.pumpAndSettle();
    expect(position().pixels, shellMax);
  });

  testWidgets('NAV-F73 folded rail shows one opaque empty-live footer', (
    tester,
  ) async {
    await _setViewport(tester, const Size(844, 140));
    final harness = _FeedTestHarness(machines: [_m1]);
    addTearDown(harness.dispose);
    await harness.initialize();
    await harness.syncMachineLive(_m1.id, _emptySnapshot());
    await tester.pumpWidget(
      _buildThemedApp(
        brightness: Brightness.light,
        home: FeedShellScreen(
          sessionStore: harness.sessionStore,
          machineController: harness.machineController,
          onOpenHosts: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final footer = find.byType(HerdrFooterBar, skipOffstage: false);
    expect(footer, findsOneWidget);
    await tester.tap(find.text('SHELLS (0)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));

    expect(find.byKey(const ValueKey('feed_list_agents_view')), findsOneWidget);
    expect(footer, findsOneWidget);
    expect(find.text('MANAGE HOSTS', skipOffstage: false), findsOneWidget);
    expect(find.text('RESYNC', skipOffstage: false), findsOneWidget);
    expect(
      find.ancestor(
        of: footer,
        matching: find.byKey(const ValueKey('feed_list_shells_view')),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: footer,
        matching: find.byType(SliverFadeTransition, skipOffstage: false),
      ),
      findsNothing,
    );
    await tester.pumpAndSettle();
  });

  for (final brightness in Brightness.values) {
    for (final motion in motionSettings.entries) {
      testWidgets(
        'NAV-F76 folded portrait entity switch in ${brightness.name} with ${motion.key}',
        (tester) async {
          await _setViewport(tester, const Size(390, 190));
          final dispatcher = tester.platformDispatcher;
          dispatcher.accessibilityFeaturesTestValue = motion.value;
          addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
          final harness = _FeedTestHarness(machines: [_m1]);
          addTearDown(harness.dispose);
          await harness.initialize();
          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          harness.sessionStore.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-2'));
          harness.nextSnapshots.remove(_m1.id);
          harness.emitConnectedSyncing(_m1.id);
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

          final agent = find.widgetWithText(HerdrAgentRow, 'claude-ui');
          final shell = find.widgetWithText(HerdrAgentRow, 'zsh');
          final bar = find.byType(HerdrEntitySwitchBar);
          final underline = find.descendant(
            of: bar,
            matching: find.byType(FractionallySizedBox),
          );
          final start = tester.getTopLeft(underline).dx;
          final travel = tester.getSize(bar).width / 2;
          final barElement = tester.element(bar);
          final scroll = find.ancestor(
            of: bar,
            matching: find.byType(Scrollable),
          );
          tester.state<ScrollableState>(scroll).position.jumpTo(16);
          await tester.pump();
          expect(agent, findsOneWidget);
          final agentTop = tester.getTopLeft(agent).dy;

          double opacityOf(Finder row) => tester
              .widget<SliverFadeTransition>(
                find.ancestor(
                  of: row,
                  matching: find.byType(SliverFadeTransition),
                ),
              )
              .opacity
              .value;

          await tester.tap(find.text('SHELLS (1)'));
          await tester.pump();
          final instant =
              motion.value.disableAnimations || motion.value.reduceMotion;
          if (instant) {
            expect(agent, findsNothing);
            expect(opacityOf(shell), 1.0);
            expect(tester.getTopLeft(underline).dx, start + travel);
          } else {
            expect(agent, findsOneWidget);
            expect(shell, findsOneWidget);
            expect(opacityOf(agent), 1.0);
            expect(opacityOf(shell), 0.0);

            await tester.pump(const Duration(milliseconds: 70));
            final progress = Curves.easeOut.transform(0.5);
            expect(opacityOf(agent), inExclusiveRange(0.0, 1.0));
            expect(opacityOf(shell), closeTo(progress, 1e-6));
            expect(tester.getTopLeft(agent).dy, agentTop);
            expect(
              tester.getTopLeft(underline).dx,
              closeTo(start + travel * progress, 1e-6),
            );
            expect(tester.element(bar), same(barElement));
          }

          final activeView = find.byKey(
            const ValueKey('feed_list_shells_view'),
          );
          expect(bar, findsOneWidget);
          for (final chrome in [bar, find.byType(HerdrBanner)]) {
            final visibleChrome = chrome.hitTestable();
            expect(
              find.descendant(of: activeView, matching: visibleChrome),
              findsOneWidget,
            );
            expect(visibleChrome, findsOneWidget);
            expect(
              find.ancestor(
                of: visibleChrome,
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is SliverFadeTransition ||
                      (widget is FadeTransition && widget.opacity.value < 1),
                ),
              ),
              findsNothing,
            );
          }

          if (!instant) {
            await tester.pump(const Duration(milliseconds: 70));
            expect(opacityOf(shell), 1.0);
            expect(tester.getTopLeft(underline).dx, start + travel);
          }
          await tester.pumpAndSettle();
          expect(agent, findsNothing);
          expect(shell, findsOneWidget);
        },
      );
    }

    testWidgets(
      'NAV-F76 folded portrait shows one opaque empty-live footer in ${brightness.name}',
      (tester) async {
        await _setViewport(tester, const Size(390, 140));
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

        await tester.tap(find.text('SHELLS (0)'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));

        final footer = find.byType(HerdrFooterBar, skipOffstage: false);
        expect(
          find.byKey(const ValueKey('feed_list_agents_view')),
          findsOneWidget,
        );
        expect(footer, findsOneWidget);
        expect(
          find.ancestor(
            of: footer,
            matching: find.byKey(const ValueKey('feed_list_shells_view')),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: footer,
            matching: find.byType(SliverFadeTransition, skipOffstage: false),
          ),
          findsNothing,
        );

        final dispatcher = tester.platformDispatcher;
        dispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(reduceMotion: true);
        addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('feed_list_agents_view')),
          findsNothing,
        );
        expect(footer, findsOneWidget);
      },
    );
  }

  testWidgets('NAV-F76 folded portrait restores each tab scroll offset', (
    tester,
  ) async {
    await _setViewport(tester, const Size(390, 190));
    final harness = _FeedTestHarness(machines: [_m1]);
    addTearDown(harness.dispose);
    await harness.initialize();
    await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
    harness.sessionStore.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-2'));
    harness.nextSnapshots.remove(_m1.id);
    harness.emitConnectedSyncing(_m1.id);
    await tester.pumpWidget(
      _buildThemedApp(
        brightness: Brightness.light,
        home: FeedShellScreen(
          sessionStore: harness.sessionStore,
          machineController: harness.machineController,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = find.byType(HerdrEntitySwitchBar);
    final activeScroll = find.ancestor(
      of: bar,
      matching: find.byType(Scrollable),
    );
    ScrollPosition activePosition() =>
        tester.state<ScrollableState>(activeScroll).position;
    const agentsOffset = 12.0;
    const shellsOffset = 6.0;
    activePosition().jumpTo(agentsOffset);
    await tester.pump();

    await tester.tap(find.text('SHELLS (1)'));
    await tester.pump();
    expect(activePosition().pixels, 0.0);
    expect(
      tester
          .widgetList<CustomScrollView>(find.byType(CustomScrollView))
          .where((view) => view.primary ?? false),
      hasLength(1),
    );
    activePosition().jumpTo(shellsOffset);
    await tester.pump(const Duration(milliseconds: 40));

    await tester.tap(find.text('AGENTS (0)'));
    await tester.pump();
    expect(activePosition().pixels, agentsOffset);
    await tester.pumpAndSettle();

    await tester.tap(find.text('SHELLS (1)'));
    await tester.pump();
    expect(activePosition().pixels, shellsOffset);
    await tester.pumpAndSettle();
  });

  const foldedFilterAgents = {
    'working-agent': AgentStatus.working,
    'blocked-agent': AgentStatus.blocked,
    'done-agent': AgentStatus.done,
    'idle-agent': AgentStatus.idle,
  };
  SessionSnapshot foldedFilterSnapshot({required bool includeAgents}) {
    final agents = includeAgents
        ? foldedFilterAgents
        : const <String, AgentStatus>{};
    final paneCount = agents.length + 1;
    return SessionSnapshot(
      protocol: 22,
      version: '0.9.0',
      workspaces: [
        _ws(id: 'ws-1', number: 1, label: 'api', paneCount: paneCount),
      ],
      tabs: [
        _tab(
          id: 'tab-1',
          wsId: 'ws-1',
          number: 1,
          label: '',
          paneCount: paneCount,
        ),
      ],
      panes: [
        _pane(id: 'shell', wsId: 'ws-1', tabId: 'tab-1', label: 'zsh'),
        for (final agent in agents.entries)
          _pane(
            id: agent.key,
            wsId: 'ws-1',
            tabId: 'tab-1',
            label: agent.key,
            status: agent.value,
          ),
      ],
      layouts: const [],
      agents: [
        for (final agent in agents.entries)
          _agent(
            paneId: agent.key,
            wsId: 'ws-1',
            tabId: 'tab-1',
            name: agent.key,
            status: agent.value,
          ),
      ],
    );
  }

  for (final viewport in const {
    'portrait': Size(390, 145),
    'landscape': Size(844, 140),
  }.entries) {
    testWidgets(
      'NAV-F76 folded ${viewport.key} keeps the outgoing scoped rows',
      (tester) async {
        await _setViewport(tester, viewport.value);
        final harness = _FeedTestHarness(machines: [_m1]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(
          _m1.id,
          foldedFilterSnapshot(includeAgents: true),
        );
        final store = harness.sessionStore;
        store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
        harness.nextSnapshots.remove(_m1.id);
        harness.emitConnectedSyncing(_m1.id);
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: Brightness.light,
            home: FeedShellScreen(
              sessionStore: store,
              machineController: harness.machineController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final bar = find.byType(HerdrEntitySwitchBar);
        final activeScroll = find.ancestor(
          of: bar,
          matching: find.byType(Scrollable),
        );
        expect(activeScroll, findsOneWidget);
        if (viewport.key == 'portrait') {
          tester.state<ScrollableState>(activeScroll).position.jumpTo(16);
          await tester.pump();
        }

        final agentsView = find.byKey(const ValueKey('feed_list_agents_view'));
        final agentRows = find.descendant(
          of: agentsView,
          matching: find.byType(HerdrAgentRow, skipOffstage: false),
          skipOffstage: false,
        );
        Iterable<String> agentNames() =>
            tester.widgetList<HerdrAgentRow>(agentRows).map((row) => row.name);

        expect(agentNames(), unorderedEquals(foldedFilterAgents.keys));
        await tester.pumpAndSettle();

        await tester.tap(find.text('SHELLS (1)'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));

        expect(store.scopedWorkspaceKey, WorkspaceKey(_m1.id, 'ws-1'));
        final outgoingFade = tester.widget<SliverFadeTransition>(
          find.descendant(
            of: agentsView,
            matching: find.byType(SliverFadeTransition, skipOffstage: false),
            skipOffstage: false,
          ),
        );
        expect(outgoingFade.opacity.value, inExclusiveRange(0.0, 1.0));
        expect(agentNames(), unorderedEquals(foldedFilterAgents.keys));
        await tester.pumpAndSettle();
        expect(agentsView, findsNothing);
      },
    );
  }

  for (final includeAgents in [true, false]) {
    testWidgets(
      'NAV-P9 portrait Shells keeps controls pinned with ${includeAgents ? 'agents' : 'zero agents'}',
      (tester) async {
        await _setViewport(tester, const Size(390, 255));
        final harness = _FeedTestHarness(machines: [_m1]);
        addTearDown(harness.dispose);
        await harness.initialize();
        await harness.syncMachineLive(
          _m1.id,
          foldedFilterSnapshot(includeAgents: includeAgents),
        );
        final store = harness.sessionStore;
        store.setEntityView(FeedEntityView.shells);
        store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
        harness.nextSnapshots.remove(_m1.id);
        harness.emitConnectedSyncing(_m1.id);
        await tester.pumpWidget(
          _buildThemedApp(
            brightness: Brightness.light,
            home: FeedShellScreen(
              sessionStore: store,
              machineController: harness.machineController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(HerdrWorkspaceTitle), findsOneWidget);
        expect(find.byType(HerdrBanner), findsOneWidget);
        expect(
          find.ancestor(
            of: find.byType(HerdrEntitySwitchBar),
            matching: find.byType(CustomScrollView),
          ),
          findsNothing,
        );
      },
    );
  }

  testWidgets('NAV-F73 folded rail hides outgoing chrome without moving rows', (
    tester,
  ) async {
    await _setViewport(tester, const Size(844, 140));
    final harness = _FeedTestHarness(machines: [_m1]);
    addTearDown(harness.dispose);
    await harness.initialize();
    await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
    harness.sessionStore.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-2'));
    harness.nextSnapshots.remove(_m1.id);
    harness.emitConnectedSyncing(_m1.id);
    await tester.pumpWidget(
      _buildThemedApp(
        brightness: Brightness.light,
        home: FeedShellScreen(
          sessionStore: harness.sessionStore,
          machineController: harness.machineController,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final agents = find.byKey(const ValueKey('feed_list_agents_view'));
    final shells = find.byKey(const ValueKey('feed_list_shells_view'));
    Finder inView(Finder view, Finder child) =>
        find.descendant(of: view, matching: child, skipOffstage: false);
    final agent = inView(
      agents,
      find.widgetWithText(HerdrAgentRow, 'claude-ui', skipOffstage: false),
    );
    final banner = find.text(
      'SESSION SYNC FAILED · mbp-m3',
      skipOffstage: false,
    );
    final start = tester.getTopLeft(agent).dy;

    await tester.tap(find.textContaining(RegExp(r'^SHELLS \(\d+\)$')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));

    expect(tester.getTopLeft(agent).dy, start);
    Finder chromeIn(Finder view) => find.ancestor(
      of: inView(view, banner),
      matching: find.byType(Visibility),
    );

    final outgoingChrome = chromeIn(agents);
    final activeChrome = chromeIn(shells);
    expect(tester.widget<Visibility>(outgoingChrome).visible, isFalse);
    expect(tester.widget<Visibility>(activeChrome).visible, isTrue);
    await tester.pumpAndSettle();
  });

  testWidgets('NAV-F73 folded rail keeps one shared scroll offset', (
    tester,
  ) async {
    await _setViewport(tester, const Size(844, 140));
    final harness = _FeedTestHarness(machines: [_m1]);
    addTearDown(harness.dispose);
    await harness.initialize();
    await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
    await tester.pumpWidget(
      _buildThemedApp(
        brightness: Brightness.light,
        home: FeedShellScreen(
          sessionStore: harness.sessionStore,
          machineController: harness.machineController,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = find.byType(HerdrEntitySwitchBar);
    final underline = find.descendant(
      of: bar,
      matching: find.byType(FractionallySizedBox),
    );
    final underlineStart = tester.getTopLeft(underline).dx;
    final activeScroll = find.ancestor(
      of: bar,
      matching: find.byType(Scrollable),
    );
    ScrollPosition activePosition() =>
        tester.state<ScrollableState>(activeScroll).position;
    final start = tester.getTopLeft(bar).dy;
    const sharedOffset = 4.0;
    final outgoing = activePosition();
    outgoing.jumpTo(sharedOffset);
    await tester.pump();
    expect(tester.getTopLeft(bar).dy, start - sharedOffset);

    await tester.tap(find.text('SHELLS (1)'));
    await tester.pump();
    final shellMax = activePosition().maxScrollExtent;
    expect(shellMax, greaterThan(sharedOffset));
    expect(activePosition().pixels, sharedOffset);
    expect(tester.getTopLeft(bar).dy, start - sharedOffset);

    // A scroll update from the outgoing view must not overwrite the offset
    // the incoming view will restore on a quick switch back.
    outgoing.jumpTo(outgoing.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 40));
    final reverseFrom = tester.getTopLeft(underline).dx;
    expect(
      reverseFrom,
      closeTo(
        underlineStart +
            tester.getSize(bar).width / 2 * Curves.easeOut.transform(40 / 140),
        1e-6,
      ),
    );
    await tester.tap(find.text('AGENTS (4)'));
    await tester.pump();
    expect(bar, findsOneWidget);
    expect(tester.getTopLeft(underline).dx, closeTo(reverseFrom, 1e-6));
    expect(activePosition().pixels, sharedOffset);
    await tester.pump(const Duration(milliseconds: 70));
    expect(bar, findsOneWidget);
    expect(
      tester.getTopLeft(underline).dx,
      closeTo(
        reverseFrom +
            (underlineStart - reverseFrom) * Curves.easeOut.transform(0.5),
        1e-6,
      ),
    );
    await tester.pumpAndSettle();
    expect(bar, findsOneWidget);
    expect(tester.getTopLeft(underline).dx, underlineStart);

    activePosition().jumpTo(shellMax + 10);
    await tester.pump();
    harness.sessionStore.setEntityView(FeedEntityView.shells);
    await tester.pump();
    expect(activePosition().pixels, shellMax);
    await tester.pumpAndSettle();
  });

  testWidgets('NAV-F69 an outgoing rail list cannot move or save its offset', (
    tester,
  ) async {
    await _setViewport(tester, const Size(844, 144));
    final harness = _FeedTestHarness(machines: [_m1]);
    addTearDown(harness.dispose);
    await harness.initialize();
    await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
    await tester.pumpWidget(
      _buildThemedApp(
        brightness: Brightness.light,
        home: FeedShellScreen(
          sessionStore: harness.sessionStore,
          machineController: harness.machineController,
        ),
      ),
    );
    await tester.pumpAndSettle();

    ScrollPosition position(String view) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(ValueKey('feed_list_${view}_view')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    final agents = position('agents');
    agents.jumpTo(agents.maxScrollExtent / 2);
    unawaited(
      agents.animateTo(
        agents.maxScrollExtent,
        duration: const Duration(milliseconds: 500),
        curve: Curves.linear,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(agents.isScrollingNotifier.value, isTrue);

    await tester.tap(find.text('SHELLS (1)'));
    await tester.pump();
    final frozenOffset = position('agents').pixels;
    await tester.pump(const Duration(milliseconds: 70));
    expect(
      position('agents').pixels,
      frozenOffset,
      reason: 'The outgoing scroll animation must freeze during the fade.',
    );

    final oldOutgoing = position('agents');
    final oldIncoming = position('shells');
    // Scrollable recreates its positions when the inherited pixel ratio changes.
    tester.view.devicePixelRatio = 2.0;
    tester.view.physicalSize = const Size(1688, 288);
    await tester.pump();
    final outgoing = position('agents');
    final incoming = position('shells');
    expect(outgoing, isNot(same(oldOutgoing)));
    expect(incoming, isNot(same(oldIncoming)));
    final shellOffset = incoming.pixels;
    expect(outgoing.maxScrollExtent, greaterThan(shellOffset));
    // Simulate a late position update from the still-mounted outgoing list.
    outgoing.jumpTo(outgoing.maxScrollExtent);
    await tester.pumpAndSettle();

    await tester.tap(find.text('AGENTS (4)'));
    await tester.pumpAndSettle();
    expect(
      position('agents').pixels,
      shellOffset,
      reason: 'The incoming list must own the saved offset during the fade.',
    );
  });

  for (final brightness in Brightness.values) {
    testWidgets('NAV-F55 fullscreen prev/next skips the slide in $brightness', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      final dispatcher = tester.platformDispatcher;
      dispatcher.platformBrightnessTestValue = brightness;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await _launchNavP8(tester, initialRoute: '/feed');
      final store = _mountedFeed(tester).sessionStore;
      final firstPane = PaneKey(_m1.id, 'pane-1');
      store.openFullscreenPane(firstPane);
      await tester.pumpAndSettle();

      for (final forward in [true, false]) {
        final button = forward ? 'next' : 'previous';
        await tester.tap(find.byKey(ValueKey('feed_agent_switcher_$button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));

        final activePane = store.fullscreenPaneKey!;
        expect(activePane, forward ? isNot(firstPane) : firstPane);
        final pane = find.byKey(
          ValueKey<(PaneKey, int)>((activePane, forward ? 1 : -1)),
        );
        final slide = find.ancestor(
          of: pane,
          matching: find.byType(SlideTransition),
        );
        expect(
          tester.widget<SlideTransition>(slide.first).position.value,
          Offset.zero,
        );
      }
    });

    testWidgets('NAV-F55 top sheet opens immediately in $brightness', (
      tester,
    ) async {
      await _setViewport(tester, layouts.first);
      final dispatcher = tester.platformDispatcher;
      dispatcher.platformBrightnessTestValue = brightness;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await _launchNavP8(tester, initialRoute: '/feed');
      await tester.tap(find.byType(HerdrPopoverButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final sheet = tester.element(find.byType(HerdrTopSheet));
      final route = ModalRoute.of(sheet)!;
      expect(route.animation!.isCompleted, isTrue);
      expect(route.transitionDuration, Duration.zero);
    });
  }

  testWidgets('NAV-P8 a partial iOS swipe settles under reduced motion', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final dispatcher = tester.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      reduceMotion: true,
    );
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await _setViewport(tester, layouts.first);
    await _launchNavP8(tester, initialRoute: '/feed');
    _mountedFeed(tester).sessionStore
        .openFullscreenPane(PaneKey(_m1.id, 'pane-1'));
    await tester.pumpAndSettle();
    final terminal = _appRoutes(tester).last as TransitionRoute<dynamic>;
    final navigator = terminal.navigator!;
    final gesture = await tester.startGesture(const Offset(2, 220));
    await gesture.moveBy(const Offset(42, 0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(75, 0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(navigator.userGestureInProgress, isTrue);
    expect(terminal.reverseTransitionDuration, isNot(Duration.zero));
    expect(terminal.animation!.value, inExclusiveRange(0.0, 1.0));
    await gesture.up();
    await tester.pump();
    expect(terminal.animation!.value, inExclusiveRange(0.0, 1.0));
    await tester.pumpAndSettle();
    expect(navigator.userGestureInProgress, isFalse);
    expect(terminal.reverseTransitionDuration, Duration.zero);
    expect(terminal.animation!.isCompleted, isTrue);
    expect(_appRoutes(tester).last, same(terminal));
  });

  testWidgets('NAV-P8 first manual SAVE parents management under Hosts', (
    tester,
  ) async {
    await _setViewport(tester, layouts.first);
    final harness = await _launchNavP8(tester, machines: []);
    _expectAppPages(tester, ['/hosts/manage']);
    await _tapNav(tester, find.text('+ ADD HOST'));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'First host');
    await tester.enterText(fields.at(1), 'first.example.net');
    await tester.enterText(fields.at(2), 'alexis');
    await _tapNav(tester, find.byType(HerdrSwitch));
    await _tapNav(tester, find.text('SAVE'));
    _expectAppPages(tester, ['/hosts', '/hosts/manage']);
    expect(harness.gateway.sentCommands.whereType<ConnectMachine>(), isEmpty);
    await _backNav(tester, system: true);
    _expectAppPages(tester, ['/hosts']);

    await _tapNav(tester, find.text('+ ADD HOST'));
    await tester.enterText(fields.at(0), 'Second host');
    await tester.enterText(fields.at(1), 'second.example.net');
    await tester.enterText(fields.at(2), 'alexis');
    await _tapNav(tester, find.byType(HerdrSwitch));
    await _tapNav(tester, find.text('SAVE'));
    _expectAppPages(tester, ['/hosts']);
    expect(find.text('Second host'), findsOneWidget);
  });

  for (final target in ['hosts', 'feed', 'hosts/new', 'details', 'keys']) {
    testWidgets('NAV-P8 all-hosts block at $target', (tester) async {
      await _setViewport(tester, layouts.first);
      final initial = target == 'details' ? '/hosts/${_m1.id}' : '/$target';
      final harness = await _launchNavP8(tester, initialRoute: initial);
      final session = _appRoutes(tester).last;
      final controller = switch (target) {
        'hosts' =>
          tester
              .widget<HostsScreen>(find.byType(HostsScreen))
              .machineController,
        'feed' => _mountedFeed(tester).machineController,
        'hosts/new' =>
          tester
              .widget<MachineFormScreen>(find.byType(MachineFormScreen))
              .controller,
        'details' =>
          tester
              .widget<MachineDiagnosticsScreen>(
                find.byType(MachineDiagnosticsScreen),
              )
              .controller,
        _ =>
          tester.widget<KeysListScreen>(find.byType(KeysListScreen)).controller,
      };
      if (target == 'hosts' || target == 'feed') {
        await _tapNav(tester, find.byType(HerdrPopoverButton));
        expect(find.byType(HerdrTopSheet), findsOneWidget);
      }
      harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
          PlatformException(code: 'locked');
      await controller.reloadStores(connectAuto: false);
      await tester.pumpAndSettle();
      expect(find.byType(HerdrTopSheet), findsNothing);
      if (target == 'hosts' || target == 'feed') {
        await _expectPlatformBackFromRoot(tester, '/hosts/manage');
      } else {
        expect(_appRoutes(tester).last, same(session));
        _expectAppPages(tester, ['/hosts/manage', initial]);
        await _backNav(tester, system: true);
      }
      _expectAppPages(tester, ['/hosts/manage']);
      expect(find.byType(HerdrBackButton), findsNothing);
    });
  }
}

void main() {
  _navP8Tests();
  _navP9Tests();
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
            .pushNamed('/hosts/new'),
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
      await waitFor(() => find.text(savedName).evaluate().isNotEmpty);
      await tester.tap(find.text(savedName));
      await tester.pumpAndSettle();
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
        '/feed?host=${saved.id}',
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
        testWidgets('credential precedence in feed at $viewport', (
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
              await tester.pumpWidget(
                _buildThemedApp(
                  brightness: brightness,
                  home: FeedShellScreen(
                    sessionStore: harness.sessionStore,
                    machineController: controller,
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

              expect(retries, isEmpty);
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

          final triageTrigger = find.text('!2');
          expect(find.widgetWithText(HerdrTopBar, 'ALL HOSTS'), findsOneWidget);
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.byType(HerdrPopoverButton), findsOneWidget);
          expect(tester.getRect(find.byType(HerdrTopBar)).height, 40);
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
        'FEED-SCOPED-HOST & FEED-SCOPED-WS show scoped counts and direct rows',
        (tester) async {
          await _setViewport(tester, const Size(390, 780));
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
                initialHostScope: _m1.id,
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

          expect(find.byType(HerdrWorkspaceTitle), findsOneWidget);
          expect(find.byType(HerdrWorkspaceHeader), findsNothing);
          expect(find.byType(HerdrTopSheet), findsNothing);
          expect(find.textContaining('rev:418'), findsNothing);
          for (final name in ['claude-1', 'codex-review', 'test-watcher']) {
            expect(find.text(name), findsOneWidget);
          }
          expect(find.text('AGENTS (3)'), findsOneWidget);
          expect(find.text('SHELLS (0)'), findsOneWidget);
          expect(byHerdrIcon(HerdrIconName.moreVert), findsNothing);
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
              initialHostScope: _m1.id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(HerdrTopBar),
            matching: find.text('mbp-m3'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('HOST SCOPE:'), findsNothing);
      });

      testWidgets(
        'NAV-HOSTS: security phase precedence over stale, modal return-in-place, and V2 PluginExtensionRegistry visibility',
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
              home: HostsScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onManageHosts: () {},
                onOpenFeed: (_) {},
                onTriage: (_, _) async {},
                pluginRegistry: PluginExtensionRegistry(const []),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('V2 PLUGINS'), findsNothing);
          // m3 shows KEY chip (security precedence over STALE!), zero inline buttons.
          final sheetScope = find.byType(HostsScreen);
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

          // Re-render with populated PluginExtensionRegistry -> V2 PLUGINS visible.
          await tester.pumpWidget(
            _buildThemedApp(
              brightness: brightness,
              home: HostsScreen(
                sessionStore: harness.sessionStore,
                machineController: harness.machineController,
                onManageHosts: () {},
                onOpenFeed: (_) {},
                onTriage: (_, _) async {},
                pluginRegistry: registry,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('V2 PLUGINS'), findsOneWidget);
          expect(find.text('herdr-greenlight'), findsOneWidget);
          await tester.tap(find.text('herdr-greenlight'));
          await tester.pumpAndSettle();
          expect(openedPluginMachine, _m1.id);

          // The security modal returns to Hosts when cancelled.
          await tester.tap(
            find.descendant(
              of: find.byType(HostsScreen),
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
          expect(find.text('MANAGE HOSTS'), findsOneWidget);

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
          harness.sessionStore.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('!2'));
          await tester.pumpAndSettle();

          expect(find.textContaining('ATTENTION TRIAGE'), findsOneWidget);
          expect(find.text('NEEDS ATTENTION (2)'), findsOneWidget);
          expect(find.text('OFFLINE / STALE (1)'), findsOneWidget);
          expect(find.text('JUMP'), findsNothing);
          expect(find.text('VIEW'), findsNothing);

          // Tap codex-deploy row on m2 directly -> scopes to m2 and clears the conflicting workspace.
          await tester.tap(
            find.descendant(
              of: find.byType(HerdrTopSheet),
              matching: find.text('codex-deploy'),
            ),
          );
          await tester.pumpAndSettle();
          expect(jumpedTo, PaneKey(_m2.id, 'pane-m2-1'));
          expect(harness.sessionStore.activeHostScope, _m2.id);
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
          expect(find.byType(HerdrWorkspaceTitle), findsOneWidget);
        },
      );

      testWidgets(
        'FEED-SYNC-ERR renders top danger banner with RESYNC + DIAG',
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
          await _scopeWsViaUi(tester, '1:api');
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
          expect(harness.sessionStore.scopedWorkspaceKey, isNull);
          expect(harness.sessionStore.activeHostScope, _m2.id);
          harness.sessionStore.clearWorkspaceScope();
          expect(harness.sessionStore.activeHostScope, _m2.id);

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
          expect(find.bySemanticsLabel(longName), findsOneWidget);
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
          harness.sessionStore.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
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
            find.byType(HerdrWorkspaceTitle),
          );
          final bannerRectBefore = tester.getRect(
            find.byType(HerdrEntitySwitchBar),
          );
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
            tester.getRect(find.byType(HerdrWorkspaceTitle)),
            equals(headerBtnRectBefore),
          );
          expect(
            tester.getRect(find.byType(HerdrEntitySwitchBar)),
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
            tester.getRect(find.byType(HerdrWorkspaceTitle)),
            equals(headerBtnRectBefore),
          );
          expect(
            tester.getRect(find.byType(HerdrEntitySwitchBar)),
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
          expect(splitCustomScroll.primary, isFalse);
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
          harness.sessionStore.clearWorkspaceScope();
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

          // All three scoped agents are eligible for Tablet split.
          await _scopeWsViaUi(tester, '1:api');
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
          await _tapNav(tester, find.text('SPLIT 2'));
          harness.sessionStore.setDualRightPane(PaneKey(_m1.id, 'pane-3'));
          await tester.pumpAndSettle();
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

          await harness.syncMachineLive(_m1.id, _sampleM1Snapshot());
          await tester.pumpAndSettle();
          expect(find.text('SESSION SYNC FAILED · mbp-m3'), findsNothing);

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
          harness.sessionStore.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-a'));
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
          expect(find.byType(HerdrBackButton), findsOneWidget);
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

          harness.sessionStore.setHostScope(_m2.id);
          await tester.pumpAndSettle();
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
          await tester.pumpAndSettle();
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
          final terminalScroll = find
              .descendant(
                of: find.byType(ListView).first,
                matching: find.byType(Scrollable),
              )
              .first;
          final position = tester
              .state<ScrollableState>(terminalScroll)
              .position;
          expect(position.physics.shouldAcceptUserOffset(position), isTrue);

          // Rotation continuity + clearing _openedFromFullscreen via ‹ RAIL:
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          await _setViewport(tester, const Size(390, 780));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          expect(find.text('AGENTS (4)'), findsWidgets);

          // Re-enter Vue 2, then simulate PopScope system back -> returns to Vue 1 preserving expanded p-a1!
          await tester.tap(byHerdrIcon(HerdrIconName.openInFull));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
          final NavigatorState nav = tester.state(find.byType(Navigator));
          await nav.maybePop();
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBackButton), findsOneWidget);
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
          singleHostHarness.sessionStore.scopeWorkspace(
            WorkspaceKey(m1.id, 'ws-1'),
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
          twoHostHarness.sessionStore.scopeWorkspace(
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
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_previous')),
          );
          await tester.pumpAndSettle();
          expect(
            twoHostHarness.sessionStore.fullscreenPaneKey,
            PaneKey(m1.id, 'p1'),
          );
          expect(find.text('AGENT 1/2'), findsOneWidget);

          // Open NAV-TRIAGE, then rotate Portrait (40dp) -> Landscape (32dp) -> scrim/sheet top updates cleanly without gap!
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
          rotationHarness.sessionStore.scopeWorkspace(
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
          rotationHarness.sessionStore.setFocusedDetailPane(
            PaneKey(m1.id, 'pd1'),
          );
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
          rotationHarness.sessionStore.foldPane(PaneKey(m1.id, 'pd2'));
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

          // Scoped title survives the layout change; unscoped headers
          // retain their compact landscape row height.
          harness.sessionStore.setHostScope(pwMachine.id);
          await tester.pumpAndSettle();
          await _scopeWsViaUi(tester, '1:api');
          await _setViewport(tester, const Size(844, 390));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrWorkspaceTitle), findsOneWidget);
          expect(tester.takeException(), isNull);
          await _tapNav(tester, find.byType(HerdrBackButton));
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
          unawaited(harness.sessionStore.resyncMachine(_m1.id));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pump();
          expect(
            harness.sessionStore.stateFor(_m1.id)!.syncPhase,
            SessionSyncPhase.syncing,
          );
          expect(find.text('· SYNCING…'), findsOneWidget);
          expect(find.text('· STALE'), findsNothing);

          // A disconnected host dismisses the terminal route.
          harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
          await tester.pumpAndSettle();
          expect(find.byType(FeedAgentSwitcher), findsNothing);
          expect(find.text('· LIVE'), findsNothing);
        },
      );

      testWidgets(
        'NAV-P8 switcher wraps N to 1 and the counter stays inert ($tag)',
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
          expect(find.byType(HerdrTopSheet), findsNothing);
          expect(find.text('AGENT 1/$total'), findsOneWidget);
          harness.sessionStore.setEntityView(FeedEntityView.shells);
          harness.sessionStore.openFullscreenPane(PaneKey(_m1.id, 'pane-5'));
          await tester.pumpAndSettle();
          expect(find.text('SHELL 1/1'), findsOneWidget);
          await tester.tap(find.text('SHELL 1/1'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsNothing);
          expect(find.text('SHELL 1/1'), findsOneWidget);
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
          await tester.pumpAndSettle();
          intents.value = FeedOpenAgentIntent(agent);
          await tester.pumpAndSettle();
          expect(intents.value, isNull);
          expect(store.activeEntityView, FeedEntityView.agents);
          final portrait =
              resolveFeedLayoutMode(size) == FeedLayoutMode.singleColumn;
          if (portrait) {
            expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-1'));
          } else {
            expect(store.focusedDetailPaneKey, PaneKey(_m1.id, 'pane-1'));
          }

          store.setEntityView(FeedEntityView.shells);
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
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
        'NAV-P8 empty live feed keeps RESYNC and MANAGE HOSTS on a squeezed viewport ($tag)',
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
          expect(find.text('MANAGE HOSTS'), findsOneWidget);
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
          find.descendant(of: bar, matching: find.text('ALL HOSTS')),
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

        await tester.tap(find.byType(HerdrPopoverButton).last);
        await tester.pumpAndSettle();
        await expectFooterPinned();
        // Two blocked Agents in the fixture (pane-1, pane-m2-1).
        expect(find.text('ATTENTION TRIAGE │ 2 BLOCKED'), findsOneWidget);
        await tester.tap(_sheetClose());
        await tester.pumpAndSettle();
      });

      testWidgets('NAV-P7 NOTHING NEEDS ATTENTION ($tag)', (tester) async {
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

      testWidgets('NAV-P8 FEED-SYNCING keeps the host title ($tag)', (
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
            matching: find.text('ALL HOSTS'),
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
        // The host scope stays visible while the snapshot is pending.
        expect(
          find.descendant(
            of: find.byType(HerdrTopBar),
            matching: find.text('ALL HOSTS'),
          ),
          findsOneWidget,
        );
      });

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
        },
      );

      testWidgets('NAV-P9 scoping restores the remembered host scope ($tag)', (
        tester,
      ) async {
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
      });

      testWidgets(
        'NAV-P8 NAV-TRIAGE row replaces the TAB-DUAL-TERM right pane ($tag)',
        (tester) async {
          if (resolveFeedLayoutMode(size) != FeedLayoutMode.tablet) {
            return;
          }
          final harness = await pumpAcceptance(tester);
          await _scopeWsViaUi(tester, '1:api');
          await tester.tap(find.text('SPLIT 2'));
          await tester.pumpAndSettle();
          expect(harness.sessionStore.dualRightPaneKey, isNotNull);
          await tester.tap(find.byType(HerdrPopoverButton).last);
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
          expect(harness.sessionStore.scopedWorkspaceKey, isNull);
          expect(harness.sessionStore.activeHostScope, _m2.id);
          harness.sessionStore.clearWorkspaceScope();
          expect(harness.sessionStore.activeHostScope, _m2.id);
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
        'NAV-P9 workspace chevron: the current scope stays when the remembered host is gone ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final store = harness.sessionStore;
          store.setHostScope(_m2.id);
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          expect(store.activeHostScope, _m1.id);
          await harness.machineController.deleteMachine(_m2.id);
          await tester.pumpAndSettle();
          await _tapNav(tester, find.byType(HerdrBackButton));
          expect(store.scopedWorkspaceKey, isNull);
          expect(store.activeHostScope, _m1.id);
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
        expect(find.byType(HerdrBackButton), findsOneWidget);
        expect(harness.sessionStore.activeHostScope, _m1.id);
        expect(harness.sessionStore.activeEntityView, FeedEntityView.agents);
      });

      testWidgets(
        'NAV-P9 the feed chevron clears the scope and restores the host ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final store = harness.sessionStore;
          store.setHostScope(_m2.id);
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(HerdrBackButton));
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, isNull);
          expect(store.activeHostScope, _m2.id);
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
          harness.emitTransportPhase(_m1.id, ConnectionPhase.disconnected);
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
          harness.sessionStore.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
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
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            clearConflictingScopes: false,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          _moveSamplePane(
            harness,
            'pane-2',
            intoScope: false,
          ); // B falls out, keeps slot 2
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('feed_agent_switcher_previous')),
          );
          await tester.pumpAndSettle();
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-1'));
          _moveSamplePane(
            harness,
            'pane-1',
            intoScope: false,
          ); // A falls out too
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
        'NAV-P9 tapping an obsolete workspace header does not scope ($tag)',
        (tester) async {
          final harness = await pumpAcceptance(tester);
          final header = find.widgetWithText(HerdrWorkspaceHeader, '#1 api');
          expect(header, findsOneWidget);
          // ws-1 closes before the next feed frame.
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
          await tester.tap(header);
          await tester.pumpAndSettle();
          expect(harness.sessionStore.scopedWorkspaceKey, isNull);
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
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            clearConflictingScopes: false,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          for (final p in ['pane-1', 'pane-2', 'pane-3']) {
            _moveSamplePane(harness, p, intoScope: false);
          }
          await tester.pumpAndSettle();
          expect(store.scopedWorkspaceKey, isNull);
          _moveSamplePane(harness, 'pane-1', intoScope: true);
          _moveSamplePane(harness, 'pane-3', intoScope: true);
          await tester.pumpAndSettle();
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-2'));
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
          intents.value = FeedOpenAgentIntent(item);
          await tester.pumpAndSettle();
          // The result path returned before touching the feed.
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
          store.scopeWorkspace(WorkspaceKey(_m1.id, 'ws-1'));
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            clearConflictingScopes: false,
          );
          await tester.pumpAndSettle();
          _moveSamplePane(harness, 'pane-2', intoScope: false);
          _moveSamplePane(harness, 'pane-1', intoScope: false);
          await tester.pumpAndSettle();
          expect(find.text('AGENT 1/2'), findsOneWidget); // [B, C]
          _moveSamplePane(harness, 'pane-2', intoScope: true);
          await tester.pumpAndSettle();
          _moveSamplePane(harness, 'pane-2', intoScope: false);
          await tester.pumpAndSettle();
          // Returning to the tab appends B after C. Keep that latest slot.
          expect(find.text('AGENT 2/2'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P7 Ctrl+R works with focus in a sheet header, not over /hosts/manage ($tag)',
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

          // NAV-TRIAGE over /hosts/manage is not feed-owned: no shortcut.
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
          final state = tester.state(
            find.byType(FeedShellScreen, skipOffstage: false),
          ) as dynamic;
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
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-1'),
            clearConflictingScopes: false,
          );
          await tester.pumpAndSettle();
          _moveSamplePane(harness, 'pane-1', intoScope: false);
          await tester.pumpAndSettle();
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            clearConflictingScopes: false,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          emit(
            EventKind.paneAgentDetected,
            const PaneAgentDetectedEvent(
              paneId: 'pane-1',
              workspaceId: 'ws-2',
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
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            clearConflictingScopes: false,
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
          expect(find.text('AGENT 3/3'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P9 switcher keeps an inspected pane that pane_moved renamed ($tag)',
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
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-1'),
            clearConflictingScopes: false,
          );
          await tester.pumpAndSettle();
          _moveSamplePane(harness, 'pane-1', intoScope: false);
          await tester.pumpAndSettle();
          store.openFullscreenPane(
            PaneKey(_m1.id, 'pane-2'),
            clearConflictingScopes: false,
          );
          await tester.pumpAndSettle();
          expect(find.text('AGENT 2/3'), findsOneWidget);
          emit(
            EventKind.paneMoved,
            PaneMovedEvent(
              previousPaneId: 'pane-1',
              previousWorkspaceId: 'ws-2',
              previousTabId: 'tab-2',
              pane: _pane(
                id: 'pane-1-moved',
                wsId: 'ws-2',
                tabId: 'tab-moved',
                label: 'claude-1',
                status: AgentStatus.done,
              ),
              createdTab: _tab(
                id: 'tab-moved',
                wsId: 'ws-2',
                number: 3,
                label: '',
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-2'));
          expect(find.text('AGENT 2/3'), findsOneWidget);
          await _tapNav(tester, find.bySemanticsLabel(RegExp(r'^Previous:')));
          expect(store.fullscreenPaneKey, PaneKey(_m1.id, 'pane-1-moved'));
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
    }
  }
}
