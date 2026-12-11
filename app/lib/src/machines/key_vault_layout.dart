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

/// Key detail rows (`NAV.html` `AUT-KEY-DETAIL`; AUT.md is silent on their
/// wording, the list keeps the short chips above).
String keyDetailOriginLabel(SshKeyEntry key) => switch (key.origin) {
  SshKeyOrigin.generatedEd25519 => 'Generated in-app',
  SshKeyOrigin.importedFile => 'Imported file',
  SshKeyOrigin.importedPaste => 'Imported PEM',
};

String keyDetailPassphraseLabel(SshKeyEntry key) => switch (key) {
  SshKeyEntry(isEncrypted: false) => 'Not encrypted',
  SshKeyEntry(hasStoredPassphrase: true) =>
    'Encrypted · Saved in Keychain/Keystore',
  _ => 'Encrypted · Asked on connect',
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
  final counted =
      '$names (${hosts.length} ${hosts.length == 1 ? 'host' : 'hosts'})';
  return load.quarantined.isEmpty
      ? counted
      : '$counted (plus unreadable host records)';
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

/// Shared `/keys` family page (`NAV.md` §4.0): back chevron + centered [title],
/// banners in the gutter ([banners] carry their own `12dp` inset), the body
/// [children], and a pinned [HerdrFooterBar] of [footerActions].
class KeyVaultPage extends StatelessWidget {
  const KeyVaultPage({
    super.key,
    required this.title,
    required this.children,
    this.banners = const [],
    this.footerActions = const [],
    this.hostBack = false,
    this.padded = true,
  });

  final String title;
  final List<Widget> children;

  /// [KeyVaultBanner]s drawn above [children], outside the body padding.
  final List<Widget> banners;
  final List<Widget> footerActions;
  final bool hostBack;

  /// Pads and spaces [children] as a form page; a list page lays out its own
  /// rows edge to edge.
  final bool padded;

  @override
  Widget build(BuildContext context) {
    final compact = isHerdrLandscape(context);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: padded ? HerdrSpacing.space12 : 0,
      children: children,
    );
    return HerdrScaffold(
      appBar: HerdrTopBar(
        compact: compact,
        leading: [
          HerdrBackButton(
            compact: compact,
            onPressed: () =>
                leaveKeyPage(context, hostBack ? '/hosts/manage' : '/keys'),
          ),
        ],
        title: HerdrBarTitle(title),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...banners,
                      if (padded)
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            HerdrSpacing.space14,
                            banners.isEmpty ? HerdrSpacing.space14 : 0,
                            HerdrSpacing.space14,
                            HerdrSpacing.space14,
                          ),
                          child: body,
                        )
                      else
                        body,
                    ],
                  ),
                ),
              ),
            ),
          ),
          HerdrFooterBar(
            compact: compact,
            maxContentWidth: 532,
            actions: footerActions,
          ),
        ],
      ),
    );
  }
}

/// `CLEAR SECRETS (n)` footer button of a `/keys` screen, only while the
/// session cache holds a secret (`NAV.md` §4.0): it clears RAM only and reads
/// no vault, so it shows in every vault state.
List<Widget> clearSecretsAction(
  MachineShellController controller, {
  required VoidCallback? onPressed,
}) {
  final count = controller.sessionSecretCount;
  if (count <= 0) return const [];
  return [
    HerdrSecondaryButton(
      label: 'CLEAR SECRETS ($count)',
      expanded: true,
      onPressed: onPressed,
    ),
  ];
}

/// Error banner of a `/keys` page, in the screen gutter.
class KeyVaultError extends StatelessWidget {
  const KeyVaultError(this.message, {super.key, this.title = 'KEY ERROR'});
  final String message;
  final String title;

  @override
  Widget build(BuildContext context) => HerdrBanner(
    inset: 12,
    tone: HerdrTone.danger,
    title: title,
    message: message,
  );
}
