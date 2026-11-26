import 'dart:async';

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import 'src/design_system/design_system.dart';
import 'src/machines/machines.dart';
import 'src/models/models.dart';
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
/// [HerdrThemeTokens], lifecycle forwarding, and the Machine Management UI.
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
    this.bufferUntilSyncComplete = false,
    this.now,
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

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  MachineShellController? _controller;
  TransportPoolController? _ownedPool;
  Object? _initError;
  bool _disposed = false;
  final ValueNotifier<int> _bootstrapVersion = ValueNotifier<int>(0);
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
        coordinatorLock: storeLock,
      );

      final controller = MachineShellController(
        machineRepository: machineRepo,
        knownHostRepository: knownHostRepo,
        transportPool: pool,
        coordinator: coordinator,
        launchExternalUrl: widget.launchExternalUrl,
        onOpenConnectedMachine: widget.onOpenConnectedMachine,
        bufferUntilSyncComplete: widget.bufferUntilSyncComplete,
        now: widget.now,
      );

      if (_disposed) {
        await controller.dispose();
        return;
      }

      setState(() {
        _controller = controller;
      });
      _bootstrapVersion.value++;
      if (_latestTransportLifecycle != TransportAppLifecycle.resumed) {
        controller.setAppLifecycle(_latestTransportLifecycle);
      }
      await controller.initialize();
    } catch (e) {
      if (!_disposed && mounted) {
        setState(() {
          _initError = e;
        });
        _bootstrapVersion.value++;
      }
    }
  }

  static TransportAppLifecycle? _mapLifecycle(AppLifecycleState? state) {
    return switch (state) {
      AppLifecycleState.resumed => TransportAppLifecycle.resumed,
      AppLifecycleState.paused => TransportAppLifecycle.paused,
      AppLifecycleState.detached => TransportAppLifecycle.detached,
      AppLifecycleState.inactive || AppLifecycleState.hidden || null => null,
    };
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final mapped = _mapLifecycle(state);
    if (mapped == null) return;
    _latestTransportLifecycle = mapped;
    _controller?.setAppLifecycle(mapped);
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _bootstrapVersion.dispose();
    unawaited(_controller?.dispose());
    unawaited(_ownedPool?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'herdr-anywhere',
      theme: HerdrTheme.light(),
      darkTheme: HerdrTheme.dark(),
      themeMode: ThemeMode.system,
      themeAnimationDuration: Duration.zero,
      scrollBehavior: const HerdrScrollBehavior(),
      initialRoute: '/machines',
      onGenerateInitialRoutes: (String initialRoute) => <Route<dynamic>>[
        _onGenerateRoute(RouteSettings(name: initialRoute)),
      ],
      onGenerateRoute: _onGenerateRoute,
    );
  }

  Route<dynamic> _onGenerateRoute(RouteSettings settings) {
    final name = settings.name ?? '/machines';
    if (name == '/' || name == '/machines') {
      return MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/machines'),
        builder: (_) => ValueListenableBuilder<int>(
          valueListenable: _bootstrapVersion,
          builder: (context, _, _) => _buildHome(),
        ),
      );
    }

    final controller = _controller;
    if (controller != null) {
      if (name == '/machines/new') {
        return MaterialPageRoute<bool>(
          settings: settings,
          builder: (_) => MachineFormScreen(controller: controller),
        );
      }
      final editMatch = RegExp(r'^/machines/([^/]+)/edit$').firstMatch(name);
      if (editMatch != null) {
        final machineId = Uri.decodeComponent(editMatch.group(1)!);
        return MaterialPageRoute<bool>(
          settings: settings,
          builder: (_) => MachineFormScreen(
            controller: controller,
            existingProfile: controller.machineById(machineId),
          ),
        );
      }
      final diagMatch = RegExp(r'^/machines/([^/]+)/diagnostics$')
          .firstMatch(name);
      if (diagMatch != null) {
        final machineId = Uri.decodeComponent(diagMatch.group(1)!);
        return MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => MachineDiagnosticsScreen(
            controller: controller,
            machineId: machineId,
          ),
        );
      }
    }

    return MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/machines'),
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: _bootstrapVersion,
        builder: (context, _, _) => _buildHome(),
      ),
    );
  }

  Widget _buildHome() {
    if (_initError != null) {
      return HerdrScaffold(
        appBar: const HerdrAppBar(
          title: 'Machines',
          subtitle: 'Initialization error',
          automaticallyImplyLeading: false,
        ),
        body: Padding(
          padding: const EdgeInsets.all(HerdrSpacing.space16),
          child: HerdrBanner(
            tone: HerdrTone.danger,
            title: 'Failed to initialize machine storage',
            message: '$_initError',
          ),
        ),
      );
    }

    final controller = _controller;
    if (controller == null) {
      return const HerdrScaffold(
        appBar: HerdrAppBar(
          title: 'Machines',
          subtitle: 'Tailscale SSH • Protocol 22',
          automaticallyImplyLeading: false,
        ),
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return MachinesScreen(controller: controller);
  }
}
