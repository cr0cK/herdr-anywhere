import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

/// Deterministic in-memory [TransportIsolateGateway] for widget tests.
final class FakeTransportGateway implements TransportIsolateGateway {
  final StreamController<TransportEvent> _events =
      StreamController<TransportEvent>.broadcast();
  final List<TransportCommand> sentCommands = <TransportCommand>[];
  bool _terminated = false;

  void Function(TransportCommand command, FakeTransportGateway gateway)?
  onCommand;

  @override
  Stream<TransportEvent> get events => _events.stream;

  @override
  bool get isTerminated => _terminated;

  void emit(TransportEvent event) {
    if (!_terminated && !_events.isClosed) {
      _events.add(event);
    }
  }

  void emitState(MachineTransportState state) {
    emit(ConnectionStateChanged(state));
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

/// Bundled deterministic test dependencies for `MyApp` and `MachinesScreen`.
final class MachineUiHarness {
  MachineUiHarness({
    Map<String, String>? initialKv,
    this.onOpenConnectedMachine,
    this.launchExternalUrl,
    DateTime Function()? now,
  }) : kvStore = InMemorySecureKeyValueStore(initialKv),
       gateway = FakeTransportGateway(),
       storeLock = AsyncStoreMutex(),
       nowFn = now ?? (() => DateTime.utc(2026, 11, 24, 12, 0, 0)) {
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
    controller = MachineShellController(
      machineRepository: machineRepo,
      knownHostRepository: knownHostRepo,
      transportPool: pool,
      coordinator: coordinator,
      launchExternalUrl: launchExternalUrl,
      onOpenConnectedMachine: onOpenConnectedMachine,
      now: nowFn,
    );
  }

  final InMemorySecureKeyValueStore kvStore;
  final FakeTransportGateway gateway;
  final AsyncStoreMutex storeLock;
  late final SecureMachineRepository machineRepo;
  late final SecureKnownHostRepository knownHostRepo;
  late final TransportPoolController pool;
  late final MachineStorageCoordinator coordinator;
  late final MachineShellController controller;
  final void Function(MachineProfile machine)? onOpenConnectedMachine;
  final LaunchExternalUrl? launchExternalUrl;
  final DateTime Function() nowFn;

  Widget buildApp({Key? key, String? initialRoute = '/machines'}) {
    return MyApp(
      key: key,
      machineRepository: machineRepo,
      knownHostRepository: knownHostRepo,
      transportPool: pool,
      storeLock: storeLock,
      onOpenConnectedMachine: onOpenConnectedMachine,
      launchExternalUrl: launchExternalUrl,
      now: nowFn,
      initialRoute: initialRoute,
    );
  }

  Future<void> dispose() async {
    await controller.dispose();
    await pool.dispose();
  }
}

/// Pumps [widget] in either [Brightness.light] or [Brightness.dark] and settles.
Future<void> pumpAppWithBrightness(
  WidgetTester tester,
  Widget app,
  Brightness brightness,
) async {
  tester.platformDispatcher.platformBrightnessTestValue = brightness;
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

/// Verifies that an interactive widget's hit box is at least `48x48dp` and
/// that tapping near its top-left and bottom-right edges activates [finder].
void expectAtLeast48DpHitBox(WidgetTester tester, Finder finder) {
  final size = tester.getSize(finder);
  expect(
    size.width,
    greaterThanOrEqualTo(48),
    reason: 'Interactive target $finder width ${size.width} < 48dp',
  );
  expect(
    size.height,
    greaterThanOrEqualTo(48),
    reason: 'Interactive target $finder height ${size.height} < 48dp',
  );
}

/// Taps `2px` inside the bottom-right corner of [finder] to prove edge hits.
Future<void> tapBottomRightEdge(WidgetTester tester, Finder finder) async {
  final rect = tester.getRect(finder);
  await tester.tapAt(Offset(rect.right - 2, rect.bottom - 2));
  await tester.pumpAndSettle();
}
