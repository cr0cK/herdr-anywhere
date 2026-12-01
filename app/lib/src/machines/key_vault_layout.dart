import 'package:material_ui/material_ui.dart';

import '../design_system/design_system.dart';
import '../models/models.dart';
import '../storage/storage.dart';
import 'key_file_picker.dart';
import 'machine_shell_controller.dart';

String keyDetailRoute(String id) => '/keys/${Uri.encodeComponent(id)}';

void leaveKeyPage(BuildContext context, String fallback) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) {
    navigator.pop();
  } else {
    navigator.pushReplacementNamed(fallback);
  }
}

String keyTypeLabel(SshKeyEntry key) => switch (key.keyType) {
  'ssh-ed25519' => 'ED25519',
  'ssh-rsa' => 'RSA',
  _ => key.keyType.replaceFirst('ecdsa-sha2-', 'ECDSA ').toUpperCase(),
};

String keyOriginLabel(SshKeyEntry key) => switch (key.origin) {
  SshKeyOrigin.generatedEd25519 => 'Generated',
  SshKeyOrigin.importedFile => 'Imported file',
  SshKeyOrigin.importedPaste => 'Imported PEM',
};

String keyPolicyLabel(SshKeyEntry key) => switch (key) {
  SshKeyEntry(isEncrypted: false) => 'UNENCRYPTED',
  SshKeyEntry(hasStoredPassphrase: true) => 'PASSPHRASE SAVED',
  _ => 'ASK PASSPHRASE',
};

List<MachineProfile> keyHosts(
  MachineShellController controller,
  String keyId,
) => controller.machines.where((host) => host.keyId == keyId).toList();

String keyUsageLabel(MachineShellController controller, String keyId) {
  final load = controller.machineLoad;
  if (load.isBlocked) return 'HOSTS UNAVAILABLE';
  final count = keyHosts(controller, keyId).length;
  if (load.quarantined.isNotEmpty) {
    return count == 0 ? 'USAGE UNKNOWN' : '$count+ HOSTS';
  }
  return count == 0 ? 'UNUSED' : '$count HOST${count == 1 ? '' : 'S'}';
}

String keyUsageSummary(MachineShellController controller, String keyId) {
  final load = controller.machineLoad;
  if (load.isBlocked) return 'Host store unavailable';

  final hosts = keyHosts(controller, keyId);
  if (hosts.isEmpty) {
    return load.quarantined.isEmpty
        ? 'No saved hosts'
        : 'Usage unknown (unreadable saved host records)';
  }

  final names = hosts.map((host) => host.name).join(', ');
  return load.quarantined.isEmpty
      ? names
      : '$names (plus unreadable host records)';
}

String validatedKeyName(
  MachineShellController controller,
  String name, {
  String? currentKeyId,
}) {
  final validated = validateName(name);
  if (controller.keyLoad.keys.any(
    (key) =>
        key.id != currentKeyId &&
        key.name.toLowerCase() == validated.toLowerCase(),
  )) {
    throw const FormatException('An SSH key already has that name.');
  }
  return validated;
}

String keyErrorMessage(Object error, String fallback) => switch (error) {
  SshKeyParseException(:final message) => message,
  KeyFilePickerException(:final message) => message,
  KeyStoreUnavailableException() =>
    'Keychain / Keystore is locked. Retry the vault read.',
  KeyStoreCorruptException() => 'The SSH key vault is corrupted.',
  _ => fallback,
};

class KeyVaultPage extends StatelessWidget {
  const KeyVaultPage({
    super.key,
    required this.title,
    required this.children,
    this.hostBack = false,
    this.actions = const [],
  });

  final String title;
  final List<Widget> children;
  final bool hostBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final compact = size.width >= 600 && size.height < 500;
    return HerdrScaffold(
      appBar: HerdrTopBar(
        compact: compact,
        leading: [
          HerdrTopBarCellButton(
            label: hostBack ? '‹ HOSTS' : '‹ KEYS',
            compact: compact,
            onPressed: () =>
                leaveKeyPage(context, hostBack ? '/machines' : '/keys'),
          ),
        ],
        middle: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HerdrSpacing.space8,
            ),
            child: Text(
              title,
              style: context.herdrTheme.monoBody,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        trailing: actions,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(HerdrSpacing.space14),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: HerdrSpacing.space12,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

class KeyVaultError extends StatelessWidget {
  const KeyVaultError(this.message, {super.key, this.title = 'KEY ERROR'});
  final String message;
  final String title;

  @override
  Widget build(BuildContext context) =>
      HerdrBanner(tone: HerdrTone.danger, title: title, message: message);
}
