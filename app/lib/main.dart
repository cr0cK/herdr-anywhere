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
import 'src/machines/machines.dart';
import 'src/models/models.dart';
import 'src/navigation/navigation.dart';
import 'src/session/session.dart';
import 'src/storage/storage.dart';
import 'src/transport/transport.dart';

bool _fontLicensesRegistered = false;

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
/// `/feed`, `/machines`, and `/keys` routing.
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
    (String? name) => _topRouteName = name,
  );

  MachineShellController? _controller;
  SessionStoreController? _sessionStore;
  PaneStreamCoordinator? _paneStreamCoordinator;
  TransportPoolController? _ownedPool;
  Object? _initError;
  bool _disposed = false;
  bool _initialRouteResolved = false;
  int _lastKnownMachineCount = 0;
  String? _topRouteName;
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
        _paneStreamCoordinator = paneStreamCoordinator;
      });
      _bootstrapVersion.value++;
      if (_latestTransportLifecycle != TransportAppLifecycle.resumed) {
        _applyLifecycle(_latestTransportLifecycle);
      }
      await controller.initialize();
      if (_disposed || !mounted) return;

      _lastKnownMachineCount = controller.machines.length;
      if (widget.initialRoute == null && !_initialRouteResolved) {
        _initialRouteResolved = true;
        final openMachines =
            controller.machineLoad.isBlocked ||
            controller.areAllConnectionsBlockedByKnownHosts ||
            controller.machines.isEmpty ||
            controller.areAllConfiguredHostsBlockedByAuthStores;
        final targetRoute = openMachines ? '/machines' : '/feed';
        _scheduleSingleRootNavigation(targetRoute);
      } else {
        _initialRouteResolved = true;
      }
    } catch (e) {
      if (!_disposed && mounted) {
        setState(() {
          _initError = e;
        });
        _bootstrapVersion.value++;
      }
    }
  }

  void _onControllerChanged() {
    final controller = _controller;
    if (_disposed || !mounted || controller == null) return;
    final previousCount = _lastKnownMachineCount;
    final currentCount = controller.machines.length;
    _lastKnownMachineCount = currentCount;

    final topRoute = _topRouteName;
    if (_initialRouteResolved &&
        previousCount > 0 &&
        currentCount == 0 &&
        topRoute != null &&
        Uri.tryParse(topRoute)?.path == '/feed') {
      _resetToMachinesRoot();
    }
  }

  void _defaultOpenConnectedMachine(MachineProfile machine) {
    _openFeedForHost(machine.id);
  }

  void _openFeedRoot() {
    final nav = _navigatorKey.currentState;
    if (nav != null && _routeObserver.isFeedAtRoot) {
      nav.popUntil((route) => route.isFirst);
      return;
    }
    _scheduleSingleRootNavigation('/feed');
  }

  void _openFeedForHost(String machineId) {
    final nav = _navigatorKey.currentState;
    if (nav != null && _routeObserver.isFeedAtRoot) {
      _sessionStore?.setHostScope(machineId);
      nav.popUntil((route) => route.isFirst);
      return;
    }
    final encodedId = Uri.encodeQueryComponent(machineId);
    _scheduleSingleRootNavigation('/feed?host=$encodedId');
  }

  bool _triageOpen = false;

  /// `!N` of `/machines`: `NAV-TRIAGE` over the host list, whose backdrop is the
  /// `/machines` header ([headerBuilder]). A pick opens the feed on the host of
  /// the chosen Agent or stale host; the back cell returns to the feed;
  /// `MANAGE HOSTS` is where it already is.
  Future<void> _openTriageFromMachines(
    BuildContext context,
    MachinesHeaderBuilder headerBuilder,
  ) async {
    final sessionStore = _sessionStore;
    final controller = _controller;
    if (sessionStore == null || controller == null) return;
    // One NAV-TRIAGE at a time: a second `!N` activation before the first
    // sheet is on screen would stack another route.
    if (_triageOpen) return;
    _triageOpen = true;
    final FeedSheetResult? result;
    try {
      result = await showBlockedTriageSheet(
        context: context,
        sessionStore: sessionStore,
        machineController: controller,
        resyncShortcut: false,
        headerBuilder: (ctx, open, onCell) => headerBuilder(
          ctx,
          triageOpen: open == FeedHeaderCell.triage,
          onCell: (cell) => onCell(switch (cell) {
            MachinesHeaderCell.back => FeedHeaderCell.back,
            MachinesHeaderCell.triage => FeedHeaderCell.triage,
          }),
        ),
      );
    } finally {
      _triageOpen = false;
    }
    if (_disposed || !mounted) return;
    // Storage may have locked while the sheet was open: the feed is then
    // unavailable (the same gate as the screen's Back and `!N`), so stay.
    if (!controller.isFeedAvailable) return;
    switch (result) {
      case BlockedTriageJump(:final item):
        // The agent may have unblocked or closed while the sheet was open.
        if (!canOpenLiveAgent(
          sessionStore,
          controller,
          item,
          requireBlocked: true,
        )) {
          return;
        }
        _feedIntents.value = FeedOpenAgentIntent(item);
        _openFeedRoot();
      case BlockedTriageViewStale(:final machineId):
        if (!isStaleTriageHost(sessionStore, machineId)) return;
        _feedIntents.value = FeedViewStaleHostIntent(machineId);
        _openFeedRoot();
      case FeedSheetHeaderTap(cell: FeedHeaderCell.back):
        _openFeedRoot();
      case _:
        break;
    }
  }

  void _resetToMachinesRoot() {
    _scheduleSingleRootNavigation('/machines');
  }

  void _openHostsFromFeed() {
    _navigatorKey.currentState?.pushNamed('/machines');
  }

  void _openDiagnosticsFromFeed(MachineProfile machine) {
    final encodedId = Uri.encodeComponent(machine.id);
    _navigatorKey.currentState?.pushNamed(
      '/machines/$encodedId/diagnostics?from=feed',
    );
  }

  void _scheduleSingleRootNavigation(String routeName) {
    final nav = _navigatorKey.currentState;
    if (nav != null) {
      unawaited(
        nav.pushAndRemoveUntil<void>(
          _onGenerateRoute(
            RouteSettings(name: routeName),
            zeroTransition: true,
          ),
          (_) => false,
        ),
      );
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !mounted) return;
      final deferredNav = _navigatorKey.currentState;
      if (deferredNav == null) return;
      unawaited(
        deferredNav.pushAndRemoveUntil<void>(
          _onGenerateRoute(
            RouteSettings(name: routeName),
            zeroTransition: true,
          ),
          (_) => false,
        ),
      );
    });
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
    unawaited(_paneStreamCoordinator?.dispose());
    unawaited(_sessionStore?.dispose());
    unawaited(_controller?.dispose());
    unawaited(_ownedPool?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final initialRoute = widget.initialRoute ?? '/';
    return MaterialApp(
      navigatorKey: _navigatorKey,
      navigatorObservers: <NavigatorObserver>[_routeObserver],
      title: 'herdr-anywhere',
      theme: HerdrTheme.light(),
      darkTheme: HerdrTheme.dark(),
      themeMode: ThemeMode.system,
      themeAnimationDuration: Duration.zero,
      scrollBehavior: const HerdrScrollBehavior(),
      initialRoute: initialRoute,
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
    if (zeroTransition) {
      return PageRouteBuilder<T>(
        settings: settings,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, _, _) => builder(context),
      );
    }
    return MaterialPageRoute<T>(settings: settings, builder: builder);
  }

  Route<dynamic> _onGenerateRoute(
    RouteSettings settings, {
    bool zeroTransition = false,
  }) {
    final name = settings.name ?? '/';
    final uri = Uri.tryParse(name);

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

    if (name == '/machines') {
      return _buildRoute<void>(
        settings: const RouteSettings(name: '/machines'),
        zeroTransition: zeroTransition,
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _bootstrapVersion,
          builder: (context, _, _) => _buildMachinesHome(),
        ),
      );
    }

    if (uri != null &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == 'keys' &&
        uri.pathSegments.length <= 2) {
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
              ),
              _ => _buildBootstrapPlaceholder(),
            };
          },
        ),
      );
    }

    final controller = _controller;
    if (controller != null) {
      final path = uri?.path ?? name;
      if (path == '/machines/new') {
        return MaterialPageRoute<bool>(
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
      final editMatch = RegExp(r'^/machines/([^/]+)/edit$').firstMatch(path);
      if (editMatch != null) {
        final machineId = Uri.decodeComponent(editMatch.group(1)!);
        return MaterialPageRoute<bool>(
          settings: settings,
          builder: (_) => MachineFormScreen(
            controller: controller,
            existingProfile: controller.machineById(machineId),
            onOpenFeedForHost: _openFeedForHost,
            onResetToMachines: _resetToMachinesRoot,
          ),
        );
      }
      final diagMatch = RegExp(r'^/machines/([^/]+)/diagnostics$')
          .firstMatch(path);
      if (diagMatch != null) {
        final machineId = Uri.decodeComponent(diagMatch.group(1)!);
        return MaterialPageRoute<void>(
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

    return _buildRoute<void>(
      settings: const RouteSettings(name: '/machines'),
      zeroTransition: zeroTransition,
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: _bootstrapVersion,
        builder: (context, _, _) => _buildMachinesHome(),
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
      onOpenHosts: _openHostsFromFeed,
      onOpenKeys: () => _navigatorKey.currentState?.pushNamed('/keys'),
      onAddHost: () => _navigatorKey.currentState?.pushNamed('/machines/new'),
      onOpenDiagnostics: _openDiagnosticsFromFeed,
      paneBodyBuilder: widget.paneBodyBuilder,
      terminalHeaderActionsBuilder: widget.paneHeaderActionsBuilder,
      pluginRegistry: widget.pluginRegistry,
    );
  }

  Widget _buildMachinesHome() {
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
      onOpenFeed: _openFeedRoot,
      onOpenTriage: _openTriageFromMachines,
      onOpenFeedForHost: _openFeedForHost,
      onResetToMachines: _resetToMachinesRoot,
    );
  }
}

class _RouteTrackerObserver extends NavigatorObserver {
  _RouteTrackerObserver(this.onRouteChanged);

  final void Function(String? name) onRouteChanged;
  final List<Route<dynamic>> _stack = <Route<dynamic>>[];

  bool get isFeedAtRoot {
    if (_stack.isEmpty) return false;
    final rootName = _stack.first.settings.name;
    if (rootName == null) return false;
    return Uri.tryParse(rootName)?.path == '/feed';
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.add(route);
    onRouteChanged(route.settings.name);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    onRouteChanged(
      previousRoute?.settings.name ??
          (_stack.isEmpty ? null : _stack.last.settings.name),
    );
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final idx = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (idx >= 0) {
      if (newRoute != null) {
        _stack[idx] = newRoute;
      } else {
        _stack.removeAt(idx);
      }
    } else if (newRoute != null) {
      _stack.add(newRoute);
    }
    onRouteChanged(
      newRoute?.settings.name ??
          (_stack.isEmpty ? null : _stack.last.settings.name),
    );
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    onRouteChanged(
      previousRoute?.settings.name ??
          (_stack.isEmpty ? null : _stack.last.settings.name),
    );
  }
}
