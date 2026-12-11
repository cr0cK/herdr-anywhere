import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'machine_shell_controller.dart';

/// Shared Back and store-recovery UI for host routes without a loaded profile.
class MachineUnavailableScreen extends StatelessWidget {
  const MachineUnavailableScreen({
    super.key,
    required this.controller,
    required this.title,
    this.showNotFound = false,
  });

  final MachineShellController controller;
  final String title;
  final bool showNotFound;

  @override
  Widget build(BuildContext context) {
    final isLandscape = isHerdrLandscape(context);
    final load = controller.machineLoad;
    final Widget? banner = switch (load.status) {
      MachineStoreStatus.locked => HerdrBanner(
        inset: 12,
        tone: HerdrTone.warn,
        title: 'Secure storage temporarily unavailable',
        message: load.errorMessage,
        actions: [
          HerdrPrimaryButton(
            label: 'RETRY',
            onPressed: controller.retryBlockedRead,
          ),
        ],
      ),
      MachineStoreStatus.corrupt => HerdrBanner(
        inset: 12,
        tone: HerdrTone.danger,
        title: 'Saved machine store corrupted',
        message: load.errorMessage,
      ),
      _ when showNotFound && !controller.isLoading => const HerdrBanner(
        inset: 12,
        tone: HerdrTone.warn,
        title: 'Host not found',
      ),
      _ => null,
    };

    return HerdrScaffold(
      appBar: HerdrTopBar(
        compact: isLandscape,
        leading: [
          HerdrBackButton(
            compact: isLandscape,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
        title: HerdrBarTitle(title),
      ),
      body: banner == null
          ? const Center(child: CircularProgressIndicator())
          : Align(alignment: Alignment.topCenter, child: banner),
    );
  }
}
