import 'package:flutter/widgets.dart';
import 'package:herdr_anywhere/main.dart';

import 'harness_core.dart';

export 'harness_core.dart';

/// Mounts the whole app (`MyApp`) on a [MachineUiHarness].
extension MachineUiHarnessApp on MachineUiHarness {
  Widget buildApp({Key? key, String? initialRoute = '/hosts/manage'}) {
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
}
