import 'dart:async';

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import 'src/design_system/design_system.dart';
import 'src/machines/key_detail_screen.dart';
import 'src/machines/key_file_picker.dart';
import 'src/machines/key_generate_screen.dart';
import 'src/machines/key_import_screen.dart';
import 'src/machines/keys_list_screen.dart';
import 'src/machines/machine_unavailable_screen.dart';
import 'src/machines/machines.dart';
import 'src/models/models.dart';
import 'src/navigation/navigation.dart';
import 'src/session/session.dart';
import 'src/storage/storage.dart';
import 'src/terminal/pane_terminal.dart';
import 'src/terminal/terminal_settings.dart';
import 'src/transport/transport.dart';

bool _fontLicensesRegistered = false;
const _manageHostsPath = '/hosts/manage';
const _newHostPath = '/hosts/new';

/// Registers SIL OFL-1.1 license notices for bundled `Inter` and
/// `JetBrains Mono` font families with Flutter's [LicenseRegistry].
void registerBundledFontLicenses() {
  if (_fontLicensesRegistered) return;
  _fontLicensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    final interLicense = await rootBundle.loadString(
      'assets/fonts/OFL-Inter.txt',
    );
    yield LicenseEntryWithLineBreaks(const <String>['Inter'], interLicense);
    final jbMonoLicense = await rootBundle.loadString(
      'assets/fonts/OFL-JetBrainsMono.txt',
    );
    yield LicenseEntryWithLineBreaks(const <String>[
      'JetBrains Mono',
    ], jbMonoLicense);
  });
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  registerBundledFontLicenses();
  runApp(const MyApp());
}

/// Root application shell configured with [ThemeMode.system],
/// [HerdrThemeTokens], lifecycle forwarding, session sync bootstrap, and adaptive
/// `/hosts`, `/feed`, and `/keys` routing.
class MyApp extends StatefulWidget {
  const MyApp({
    super.key,
    this.machineRepository,
    this.knownHostRepository,
    this.transportPool,
    this.transportPoolFactory,
    this.storeLock,
    this.onOpenConnectedMachine,
    this.launchExternalUrl,
    this.bufferUntilSyncComplete = true,
    this.now,
    this.paneBodyBuilder,
    this.paneHeaderActionsBuilder,
    this.pluginRegistry = const PluginExtensionRegistry.empty(),
    this.initialRoute,
    this.keyFilePicker = const FileSelectorKeyFilePicker(),
  });

  final MachineRepository? machineRepository;
  final KnownHostRepository? knownHostRepository;
  final TransportPoolController? transportPool;
  @visibleForTesting
  final Future<TransportPoolController> Function()? transportPoolFactory;
  final AsyncStoreMutex? storeLock;
  final void Function(MachineProfile machine)? onOpenConnectedMachine;
  final LaunchExternalUrl? launchExternalUrl;
  final bool bufferUntilSyncComplete;
  final DateTime Function()? now;
  final PaneTerminalBuilder? paneBodyBuilder;
  final PaneTerminalHeaderActionsBuilder? paneHeaderActionsBuilder;
  final PluginExtensionRegistry pluginRegistry;
  @visibleForTesting
  final String? initialRoute;
  final KeyFilePicker keyFilePicker;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  late final _RouteTrackerObserver _routeObserver = _RouteTrackerObserver(
    _scheduleNavigation,
  );

  late final _terminalSettings = TerminalSettings();
  MachineShellController? _controller;
  SessionStoreController? _sessionStore;
  PaneStreamCoordinator? _paneStreamCoordinator;
  TransportPoolController? _ownedPool;
  Object? _initError;
  bool _disposed = false;
  bool _initialRouteResolved = false;
  int _lastKnownMachineCount = 0;
  bool _wasBlocked = false;
  bool _recoveryPending = false;
  bool _forcedReset = false;
  bool _navigationScheduled = false;
  bool _navigationDeferred = false;
  VoidCallback? _pendingNavigation;
  final ValueNotifier<int> _bootstrapVersion = ValueNotifier<int>(0);
  final ValueNotifier<FeedShellIntent?> _feedIntents =
      ValueNotifier<FeedShellIntent?>(null);
  late TransportAppLifecycle _latestTransportLifecycle =
      _mapLifecycle(WidgetsBinding.instance.lifecycleState) ??
      TransportAppLifecycle.resumed;

  @override
  void initState() {
    super.initState();
    registerBundledFontLicenses();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    final storeLock =
        widget.storeLock ??
        widget.transportPool?.storeLock ??
        AsyncStoreMutex();
    final secureKv =
        (widget.machineRepository == null || widget.knownHostRepository == null)
        ? FlutterSecureKeyValueStore()
        : null;
    final machineRepo =
        widget.machineRepository ?? SecureMachineRepository(store: secureKv!);
    final knownHostRepo =
        widget.knownHostRepository ??
        SecureKnownHostRepository(store: secureKv!);

    final authStore = switch (machineRepo) {
      SecureMachineRepository(:final store) => store,
      _ => switch (knownHostRepo) {
        SecureKnownHostRepository(:final store) => store,
        _ => secureKv,
      },
    };
    final credentialRepo = authStore == null
        ? null
        : SecureCredentialRepository(store: authStore);
    final keyRepo = authStore == null
        ? null
        : SecureKeyRepository(store: authStore);

    try {
      final TransportPoolController pool;
      if (widget.transportPool != null) {
        pool = widget.transportPool!;
      } else if (widget.transportPoolFactory != null) {
        pool = await widget.transportPoolFactory!();
        if (_disposed) {
          await pool.dispose();
          return;
        }
        _ownedPool = pool;
      } else {
        pool = await TransportPoolController.create(
          knownHostStore: knownHostRepo,
          machineRepository: machineRepo,
          credentialRepository: credentialRepo,
          keyRepository: keyRepo,
          storeLock: storeLock,
        );
        if (_disposed) {
          await pool.dispose();
          return;
        }
        _ownedPool = pool;
      }

      final coordinator = MachineStorageCoordinator(
        machineRepository: machineRepo,
        knownHostRepository: knownHostRepo,
        transportPool: pool,
        coordinatorLock: pool.storeLock,
      );

      final controller = MachineShellController(
        machineRepository: machineRepo,
        knownHostRepository: knownHostRepo,
        transportPool: pool,
        coordinator: coordinator,
        launchExternalUrl: widget.launchExternalUrl,
        onOpenConnectedMachine:
            widget.onOpenConnectedMachine ?? _defaultOpenConnectedMachine,
        bufferUntilSyncComplete: widget.bufferUntilSyncComplete,
        now: widget.now,
      );

      final ownership = DelegatingPaneStreamOwnership();
      final sessionStore = SessionStoreController(
        machineSource: controller,
        transportPool: pool,
        paneStreamOwnership: ownership,
        now: widget.now,
      );
      final paneStreamCoordinator = PaneStreamCoordinator(
        sessionStore: sessionStore,
        transportPool: pool,
      );
      ownership.delegate = paneStreamCoordinator;

      if (_disposed) {
        await paneStreamCoordinator.dispose();
        await sessionStore.dispose();
        await controller.dispose();
        return;
      }

      controller.addListener(_onControllerChanged);

      setState(() {
        _controller = controller;
        _sessionStore = sessionStore;
        _terminalSettings.attach(sessionStore);
        _paneStreamCoordinator = paneStreamCoordinator;
      });
      _bootstrapVersion.value++;
      if (_latestTransportLifecycle != TransportAppLifecycle.resumed) {
        _applyLifecycle(_latestTransportLifecycle);
      }
      await controller.initialize();
      if (_disposed || !mounted) return;

      _lastKnownMachineCount = controller.machines.length;
      _wasBlocked = _storageBlocked;
      _initialRouteResolved = true;
      _pendingNavigation = _installInitialStack;
      _scheduleNavigation();
    } catch (e) {
      if (!_disposed && mounted) {
        setState(() {
          _initError = e;
        });
        _bootstrapVersion.value++;
      }
    }
  }

  bool get _storageBlocked {
    final controller = _controller;
    return controller != null &&
        (controller.machineLoad.isBlocked ||
            controller.areAllConnectionsBlockedByKnownHosts ||
            controller.areAllConfiguredHostsBlockedByAuthStores);
  }

  bool get _canOpenFeed => _controller?.isFeedAvailable == true;

  void _onControllerChanged() {
    final controller = _controller;
    if (_disposed || !_initialRouteResolved || controller == null) return;
    final count = controller.machines.length;
    final blocked = _storageBlocked;
    _recoveryPending |= blocked && !_wasBlocked;
    if (!controller.machineLoad.isBlocked) {
      _forcedReset |= count == 0 && _lastKnownMachineCount > 0;
      _lastKnownMachineCount = count;
    }
    _wasBlocked = blocked;
    _scheduleNavigation();
  }

  void _scheduleNavigation() {
    if (_disposed ||
        !_initialRouteResolved ||
        _navigationScheduled ||
        _navigationDeferred) {
      return;
    }
    _navigationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _navigationScheduled = false;
      final nav = _navigatorKey.currentState;
      if (_disposed || nav == null) return;
      final terminal = _routeObserver.terminal;
      _navigationDeferred = deferNavigation(nav, terminal, () {
        _navigationDeferred = false;
        _scheduleNavigation();
      });
      if (_navigationDeferred) return;

      final action = _pendingNavigation;
      _pendingNavigation = null;
      if (_forcedReset || (_recoveryPending && _storageBlocked)) {
        final retainPage = !_forcedReset;
        _forcedReset = false;
        _recoveryPending = false;
        _installRecoveryStack(nav, retainPage: retainPage);
        return;
      }
      _recoveryPending = false;
      if (action != null) {
        action();
        return;
      }
      final root = _routeObserver.routes.singleOrNull;
      if (_canOpenFeed && root is _MachinesRoute && root.isCurrent) {
        _installHosts(nav);
        unawaited(
          nav.push(
            _buildMachinesRoute(storage: root.storage, instantForward: true),
          ),
        );
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _installInitialStack() {
    final nav = _navigatorKey.currentState!;
    final initial = widget.initialRoute;
    if (!_canOpenFeed) {
      _replaceRoot(nav, _manageHostsPath);
      if (initial != null) {
        final uri = Uri.tryParse(initial);
        if (uri != null &&
            uri.hasAbsolutePath &&
            (uri.path == _newHostPath ||
                _hostIdFromRoute(uri) != null ||
                _isKeyRoute(uri))) {
          unawaited(nav.pushNamed(initial));
        }
      }
      return;
    }
    _installHosts(nav);
    if (initial != null && initial != '/' && initial != '/hosts') {
      unawaited(nav.pushNamed(initial));
    }
  }

  void _replaceRoot(NavigatorState nav, String path) {
    unawaited(
      nav.pushAndRemoveUntil<void>(
        _onGenerateRoute(RouteSettings(name: path), zeroTransition: true),
        (_) => false,
      ),
    );
  }

  void _installHosts(NavigatorState nav) => _replaceRoot(nav, '/hosts');

  void _installRecoveryStack(NavigatorState nav, {required bool retainPage}) {
    final page = _routeObserver.topPage;
    final path = _RouteTrackerObserver.pathOf(page);
    if (!retainPage ||
        page == null ||
        path == '/hosts' ||
        path == '/feed' ||
        page is FeedTerminalRoute) {
      _removeTerminal(nav);
      _replaceRoot(nav, _manageHostsPath);
      return;
    }
    final routes = List.of(_routeObserver.routes);
    final root = routes.first;
    if (path == _manageHostsPath) {
      for (final route
          in routes.takeWhile((route) => route != page).toList().reversed) {
        if (route is FeedTerminalRoute) route.onDiscard();
        nav.removeRoute(route);
      }
    } else {
      for (final route
          in routes
              .skip(1)
              .takeWhile((route) => route != page)
              .toList()
              .reversed) {
        if (route is FeedTerminalRoute) route.onDiscard();
        nav.removeRoute(route);
      }
      if (_RouteTrackerObserver.pathOf(root) != _manageHostsPath) {
        nav.replace(
          oldRoute: root,
          newRoute: _onGenerateRoute(
            const RouteSettings(name: _manageHostsPath),
            zeroTransition: true,
          ),
        );
      }
    }
  }

  void _removeTerminal(NavigatorState nav) {
    final terminal = _routeObserver.terminal;
    if (terminal != null) {
      terminal.onDiscard();
      nav.removeRoute(terminal);
    }
  }

  void _defaultOpenConnectedMachine(MachineProfile machine) =>
      _openFeedForHost(machine.id);

  void _openFeedForHost(String machineId) => _openFeed(host: machineId);

  void _openFeed({
    String? host,
    bool allHosts = false,
    FeedShellIntent? intent,
  }) {
    void open() {
      if (!_canOpenFeed) return;
      final nav = _navigatorKey.currentState!;
      final feed = _routeObserver.feed;
      if (feed == null && _routeObserver.departingFeed != null) {
        _pendingNavigation = open;
        return;
      }
      _removeTerminal(nav);
      if (allHosts || host != null) {
        _sessionStore?.setHostScope(host, keepWorkspace: intent == null);
      }
      if (feed != null) {
        nav.popUntil((route) => route == feed);
      } else {
        if (_routeObserver.rootPath != '/hosts') {
          _installHosts(nav);
        } else {
          nav.popUntil((route) => route.isFirst);
        }
        final route = Uri(
          path: '/feed',
          queryParameters: host == null ? null : {'host': host},
        );
        unawaited(nav.pushNamed(route.toString()));
      }
      if (intent != null) _feedIntents.value = intent;
    }

    _pendingNavigation = open;
    _scheduleNavigation();
  }

  bool _triageOpen = false;

  Future<void> _openTriageFromMachines(
    BuildContext context,
    MachinesHeaderBuilder headerBuilder,
  ) => _openTriage(
    context,
    (ctx, open, onCell) => headerBuilder(
      ctx,
      triageOpen: open == FeedHeaderCell.triage,
      onCell: (cell) => onCell(switch (cell) {
        MachinesHeaderCell.back => FeedHeaderCell.back,
        MachinesHeaderCell.triage => FeedHeaderCell.triage,
      }),
    ),
    overMachines: true,
  );

  Future<void> _openTriage(
    BuildContext context,
    FeedHeaderBuilder headerBuilder, {
    bool overMachines = false,
  }) async {
    final sessionStore = _sessionStore;
    final controller = _controller;
    if (sessionStore == null || controller == null || _triageOpen) return;
    _triageOpen = true;
    final FeedSheetResult? result;
    try {
      result = await showBlockedTriageSheet(
        context: context,
        sessionStore: sessionStore,
        machineController: controller,
        resyncShortcut: false,
        headerBuilder: headerBuilder,
      );
    } finally {
      _triageOpen = false;
    }
    if (_disposed || !_canOpenFeed) return;
    switch (result) {
      case BlockedTriageJump(:final item):
        if (!canOpenLiveAgent(
          sessionStore,
          controller,
          item,
          requireBlocked: true,
        )) {
          return;
        }
        _openFeed(host: item.machine.id, intent: FeedOpenAgentIntent(item));
      case BlockedTriageViewStale(:final machineId):
        if (!isStaleTriageHost(sessionStore, machineId)) return;
        _openFeed(host: machineId, intent: FeedViewStaleHostIntent(machineId));
      case FeedSheetHeaderTap(cell: FeedHeaderCell.back):
        if (context.mounted) unawaited(Navigator.of(context).maybePop());
      case BlockedTriageManageHosts():
        if (!overMachines) _openManageHosts();
      case _:
        break;
    }
  }

  void _resetToMachinesRoot() {
    _forcedReset = true;
    _scheduleNavigation();
  }

  void _openManageHosts() {
    _pendingNavigation = () {
      final nav = _navigatorKey.currentState!;
      _removeTerminal(nav);
      if (_routeObserver.rootPath != '/hosts') {
        _replaceRoot(nav, _manageHostsPath);
        return;
      }
      nav.popUntil((route) => route.isFirst);
      unawaited(nav.pushNamed(_manageHostsPath));
    };
    _scheduleNavigation();
  }

  void _openKeys() {
    final nav = _navigatorKey.currentState!;
    if (_routeObserver.routes.any(
      (route) => _RouteTrackerObserver.pathOf(route) == '/keys',
    )) {
      nav.popUntil((route) => _RouteTrackerObserver.pathOf(route) == '/keys');
    } else {
      unawaited(nav.pushReplacementNamed('/keys'));
    }
  }

  void _openDiagnosticsFromFeed(MachineProfile machine) {
    final encodedId = Uri.encodeComponent(machine.id);
    _navigatorKey.currentState?.pushNamed('/hosts/$encodedId?from=feed');
  }

  static TransportAppLifecycle? _mapLifecycle(AppLifecycleState? state) {
    return switch (state) {
      AppLifecycleState.resumed => TransportAppLifecycle.resumed,
      AppLifecycleState.paused => TransportAppLifecycle.paused,
      AppLifecycleState.detached => TransportAppLifecycle.detached,
      AppLifecycleState.inactive || AppLifecycleState.hidden || null => null,
    };
  }

  void _applyLifecycle(TransportAppLifecycle mapped) {
    _controller?.setAppLifecycle(mapped);
    _paneStreamCoordinator?.setLifecyclePaused(
      mapped != TransportAppLifecycle.resumed,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final mapped = _mapLifecycle(state);
    if (mapped == null) return;
    _latestTransportLifecycle = mapped;
    _applyLifecycle(mapped);
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _controller?.removeListener(_onControllerChanged);
    _bootstrapVersion.dispose();
    _feedIntents.dispose();
    _terminalSettings.dispose();
    unawaited(_paneStreamCoordinator?.dispose());
    unawaited(_sessionStore?.dispose());
    unawaited(_controller?.dispose());
    unawaited(_ownedPool?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      navigatorObservers: <NavigatorObserver>[_routeObserver],
      title: 'herdr-anywhere',
      theme: HerdrTheme.light(),
      darkTheme: HerdrTheme.dark(),
      themeMode: ThemeMode.system,
      themeAnimationDuration: Duration.zero,
      scrollBehavior: const HerdrScrollBehavior(),
      initialRoute: '/',
      onGenerateInitialRoutes: (String resolvedInitialRoute) =>
          <Route<dynamic>>[
            _onGenerateRoute(RouteSettings(name: resolvedInitialRoute)),
          ],
      onGenerateRoute: _onGenerateRoute,
    );
  }

  Route<T> _buildRoute<T>({
    required RouteSettings settings,
    required WidgetBuilder builder,
    bool zeroTransition = false,
  }) {
    return HerdrPageRoute<T>(
      settings: settings,
      builder: builder,
      instant: zeroTransition,
    );
  }

  static bool _isKeyRoute(Uri uri) => switch (uri.pathSegments) {
    ['keys'] || ['keys', _] => true,
    _ => false,
  };

  static String? _hostIdFromRoute(Uri uri) {
    if (!uri.hasAbsolutePath) return null;
    return switch (uri.pathSegments) {
      ['hosts', final id] ||
      ['hosts', final id, 'edit'] when isUuidV4(id) => id,
      _ => null,
    };
  }

  Route<dynamic> _onGenerateRoute(
    RouteSettings settings, {
    bool zeroTransition = false,
  }) {
    final name = settings.name ?? '/';
    final uri = Uri.tryParse(name);
    final path = uri?.path;

    if (name == '/') {
      return _buildRoute<void>(
        settings: const RouteSettings(name: '/'),
        zeroTransition: zeroTransition,
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _bootstrapVersion,
          builder: (context, _, _) => _buildBootstrapPlaceholder(),
        ),
      );
    }

    if (name == '/hosts') {
      return _buildRoute<void>(
        settings: settings,
        zeroTransition: zeroTransition,
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _bootstrapVersion,
          builder: (context, _, _) => _buildHostsHome(),
        ),
      );
    }

    if (uri != null && uri.path == '/feed') {
      final rawHost = uri.queryParameters['host'];
      final hostScope = (rawHost == null || rawHost.isEmpty) ? null : rawHost;
      return _buildRoute<void>(
        settings: RouteSettings(name: name),
        zeroTransition: zeroTransition,
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _bootstrapVersion,
          builder: (context, _, _) => _buildFeedHome(hostScope: hostScope),
        ),
      );
    }

    if (uri != null && _isKeyRoute(uri)) {
      return _buildRoute<void>(
        settings: settings,
        zeroTransition: zeroTransition,
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _bootstrapVersion,
          builder: (context, _, _) {
            final controller = _controller;
            if (controller == null) return _buildBootstrapPlaceholder();
            return switch (uri.pathSegments) {
              ['keys'] => KeysListScreen(controller: controller),
              ['keys', 'generate'] => KeyGenerateScreen(controller: controller),
              ['keys', 'import'] => KeyImportScreen(
                controller: controller,
                picker: widget.keyFilePicker,
                startWithFile: uri.queryParameters['mode'] == 'file',
              ),
              ['keys', final id] => KeyDetailScreen(
                controller: controller,
                keyId: id,
                justGenerated: settings.arguments == true,
                onDone: _openKeys,
                onManageHosts: _openManageHosts,
              ),
              _ => _buildBootstrapPlaceholder(),
            };
          },
        ),
      );
    }

    if (path == _manageHostsPath) {
      return _buildMachinesRoute(instant: zeroTransition);
    }

    final controller = _controller;
    if (controller != null && uri != null) {
      if (path == _newHostPath) {
        return HerdrPageRoute<bool>(
          settings: settings,
          builder: (_) => MachineFormScreen(
            controller: controller,
            initialKeyId: switch (settings.arguments) {
              final String id => id,
              _ => null,
            },
            onOpenFeedForHost: _openFeedForHost,
            onResetToMachines: _resetToMachinesRoot,
          ),
        );
      }
      final machineId = _hostIdFromRoute(uri);
      if (machineId != null) {
        if (uri.pathSegments.length == 3) {
          MachineProfile? existingProfile;
          return HerdrPageRoute<bool>(
            settings: settings,
            builder: (_) => ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                // Retry a blocked read, then keep the mounted draft through
                // later storage changes.
                final profile = existingProfile ??= controller.machineById(
                  machineId,
                );
                if (profile == null) {
                  return MachineUnavailableScreen(
                    controller: controller,
                    title: 'EDIT',
                    showNotFound: true,
                  );
                }
                return MachineFormScreen(
                  controller: controller,
                  existingProfile: profile,
                  onOpenFeedForHost: _openFeedForHost,
                  onResetToMachines: _resetToMachinesRoot,
                );
              },
            ),
          );
        }
        return HerdrPageRoute<void>(
          settings: settings,
          builder: (_) => MachineDiagnosticsScreen(
            controller: controller,
            machineId: machineId,
            onOpenFeedForHost: controller.onOpenConnectedMachine,
            onResetToMachines: _resetToMachinesRoot,
          ),
        );
      }
    }

    return _buildMachinesRoute(instant: zeroTransition);
  }

  _MachinesRoute _buildMachinesRoute({
    PageStorageBucket? storage,
    bool instant = false,
    bool instantForward = false,
  }) {
    return _MachinesRoute(
      storage: storage ?? PageStorageBucket(),
      instant: instant,
      instantForward: instantForward,
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: _bootstrapVersion,
        builder: (context, _, _) => _buildMachinesHome(context),
      ),
    );
  }

  Widget _buildBootstrapPlaceholder() {
    if (_initError != null) {
      return _buildInitErrorScaffold(_initError!);
    }
    return Builder(
      builder: (context) => HerdrScaffold(
        appBar: HerdrTopBar(
          compact: isHerdrLandscape(context),
          title: const HerdrBarTitle('HOSTS'),
        ),
        body: const Center(child: CircularProgressIndicator()),
      ),
    );
  }

  Widget _buildInitErrorScaffold(Object error) {
    return Builder(
      builder: (context) => HerdrScaffold(
        appBar: HerdrTopBar(
          compact: isHerdrLandscape(context),
          title: const HerdrBarTitle('HOSTS'),
        ),
        body: Padding(
          padding: const EdgeInsets.all(HerdrSpacing.space16),
          child: HerdrBanner(
            tone: HerdrTone.danger,
            title: 'Failed to initialize host storage',
            message: '$error',
          ),
        ),
      ),
    );
  }

  Widget _buildFeedHome({String? hostScope}) {
    if (_initError != null) {
      return _buildInitErrorScaffold(_initError!);
    }
    final controller = _controller;
    final sessionStore = _sessionStore;
    if (controller == null || sessionStore == null) {
      return _buildBootstrapPlaceholder();
    }
    return FeedShellScreen(
      sessionStore: sessionStore,
      machineController: controller,
      paneStreamCoordinator: _paneStreamCoordinator,
      initialHostScope: hostScope,
      intents: _feedIntents,
      onOpenHosts: _openManageHosts,
      onOpenDiagnostics: _openDiagnosticsFromFeed,
      paneBodyHandlesGestures: widget.paneBodyBuilder == null,
      paneBodyBuilder:
          widget.paneBodyBuilder ??
          (context, args) =>
              PaneTerminal(args: args, settings: _terminalSettings),
      terminalHeaderActionsBuilder:
          widget.paneHeaderActionsBuilder ??
          (context, args) => [
            if (!args.isMultiOpen)
              PaneTerminalModeCell(args: args, settings: _terminalSettings),
          ],
    );
  }

  Widget _buildHostsHome() {
    final controller = _controller;
    final sessionStore = _sessionStore;
    if (_initError != null || controller == null || sessionStore == null) {
      return _buildBootstrapPlaceholder();
    }
    return HostsScreen(
      sessionStore: sessionStore,
      machineController: controller,
      pluginRegistry: widget.pluginRegistry,
      onOpenFeed: (host) => _openFeed(host: host, allHosts: host == null),
      onManageHosts: _openManageHosts,
      onTriage: _openTriage,
    );
  }

  Widget _buildMachinesHome(BuildContext context) {
    if (_initError != null) {
      return _buildInitErrorScaffold(_initError!);
    }
    final controller = _controller;
    if (controller == null) {
      return _buildBootstrapPlaceholder();
    }

    return MachinesScreen(
      controller: controller,
      sessionStore: _sessionStore,
      onOpenFeed: ModalRoute.of(context)?.isFirst == true
          ? null
          : () => _navigatorKey.currentState?.maybePop(),
      onOpenTriage: _openTriageFromMachines,
      onOpenFeedForHost: _openFeedForHost,
      onResetToMachines: _resetToMachinesRoot,
    );
  }
}

class _MachinesRoute extends HerdrPageRoute<void> {
  _MachinesRoute({
    required this.storage,
    required WidgetBuilder builder,
    required super.instant,
    required super.instantForward,
  }) : super(
         settings: const RouteSettings(name: _manageHostsPath),
         builder: (context) =>
             PageStorage(bucket: storage, child: builder(context)),
       );

  final PageStorageBucket storage;
}

class _RouteTrackerObserver extends NavigatorObserver {
  _RouteTrackerObserver(this.onRouteChanged);

  final VoidCallback onRouteChanged;
  final List<Route<dynamic>> routes = [];
  Route<dynamic>? departingFeed;

  static String? pathOf(Route<dynamic>? route) =>
      Uri.tryParse(route?.settings.name ?? '')?.path;

  String? get rootPath => routes.isEmpty ? null : pathOf(routes.first);
  Route<dynamic>? get topPage =>
      routes.whereType<PageRoute<dynamic>>().lastOrNull;
  Route<dynamic>? get feed =>
      routes.where((route) => pathOf(route) == '/feed').firstOrNull;
  FeedTerminalRoute? get terminal =>
      routes.whereType<FeedTerminalRoute>().lastOrNull;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.add(route);
    onRouteChanged();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (pathOf(route) == '/feed' && route is TransitionRoute<dynamic>) {
      departingFeed = route;
      unawaited(
        route.completed.then((_) {
          departingFeed = null;
          onRouteChanged();
        }),
      );
    }
    routes.remove(route);
    onRouteChanged();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = routes.indexOf(oldRoute!);
    routes[index] = newRoute!;
    onRouteChanged();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.remove(route);
    onRouteChanged();
  }
}
