import 'package:material_ui/material_ui.dart';

import '../design_system/design_system.dart';
import '../models/models.dart';
import '../storage/storage.dart';
import 'key_vault_layout.dart';
import 'machine_shell_controller.dart';

class KeysListScreen extends StatefulWidget {
  const KeysListScreen({super.key, required this.controller});
  final MachineShellController controller;

  @override
  State<KeysListScreen> createState() => _KeysListScreenState();
}

class _KeysListScreenState extends State<KeysListScreen> {
  KeyLoadResult? _dismissedWarning;
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() action, String fallback) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = keyErrorMessage(error, fallback));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetVault() async {
    final confirmed = await HerdrModalDialog.show<bool>(
      context: context,
      builder: (context) => HerdrModalDialog(
        title: 'CONFIRM VAULT RESET?',
        destructive: true,
        badgeLabel: 'IRREVERSIBLE',
        badgeTone: HerdrTone.danger,
        actions: [
          HerdrSecondaryButton(
            label: 'CANCEL',
            onPressed: () => Navigator.pop(context, false),
          ),
          HerdrDangerButton(
            label: 'CONFIRM RESET',
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
        child: const Text(
          'This permanently removes the unreadable SSH key vault. Hosts that '
          'use those keys will need a replacement key.',
        ),
      ),
    );
    if (confirmed == true && mounted) {
      await _run(
        widget.controller.resetCorruptedKeyStore,
        'Could not reset the SSH key vault.',
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final load = controller.keyLoad;
      final canUseKeys = !controller.isLoading && !load.status.isBlocked;
      final isCurrent = ModalRoute.isCurrentOf(context) ?? true;
      void open(String route) => Navigator.of(context).pushNamed(route);
      return KeyVaultPage(
        hostBack: true,
        title: load.status.isBlocked
            ? 'SSH KEYS'
            : 'SSH KEYS (${load.keys.length})',
        actions: [
          if (load.status.isBlocked || load.keys.isNotEmpty) ...[
            HerdrTopBarCellButton(
              label: 'IMPORT',
              onPressed: canUseKeys ? () => open('/keys/import') : null,
            ),
            HerdrTopBarCellButton(
              label: 'GENERATE',
              tone: HerdrTone.accent,
              showLeftBorder: true,
              onPressed: canUseKeys ? () => open('/keys/generate') : null,
            ),
          ],
        ],
        children: [
          if (_error case final error?) KeyVaultError(error),
          if (controller.isLoading)
            const Center(child: CircularProgressIndicator())
          else if (load.status == AuthStoreStatus.corrupt)
            HerdrBanner(
              tone: HerdrTone.danger,
              title: 'KEY VAULT CORRUPTED (FAIL-CLOSED)',
              message:
                  'The key vault cannot be read. SSH key authentication is '
                  'blocked until the vault is reset.',
              actions: [
                HerdrDangerButton(
                  label: 'RESET KEY VAULT',
                  onPressed: _busy ? null : _resetVault,
                ),
              ],
            )
          else if (load.status == AuthStoreStatus.locked)
            HerdrBanner(
              tone: HerdrTone.warn,
              title: 'KEYCHAIN / KEYSTORE LOCKED',
              message:
                  'Unlock your device or signing store, then retry reading '
                  'the key vault.',
              actions: [
                HerdrPrimaryButton(
                  label: 'RETRY READ',
                  onPressed: _busy
                      ? null
                      : () => _run(
                          controller.retryBlockedRead,
                          'Could not read the SSH key vault.',
                        ),
                ),
              ],
            ),
          if (canUseKeys &&
              load.status == AuthStoreStatus.quarantined &&
              !identical(load, _dismissedWarning))
            HerdrBanner(
              tone: HerdrTone.warn,
              title: 'KEY VAULT WARNING (KEYS-ERROR)',
              message:
                  'Skipped ${load.quarantinedCount} unreadable key '
                  'record${load.quarantinedCount == 1 ? '' : 's'}.',
              actions: [
                HerdrSecondaryButton(
                  label: 'DISMISS',
                  onPressed: () => setState(() => _dismissedWarning = load),
                ),
              ],
            ),
          if (isCurrent && controller.hasSessionSecrets)
            HerdrSecondaryButton(
              label: 'CLEAR SESSION SECRETS',
              onPressed: _busy
                  ? null
                  : () => _run(
                      controller.clearSessionSecrets,
                      'Could not clear session secrets.',
                    ),
            ),
          if (canUseKeys) ...[
            if (load.keys.isEmpty)
              HerdrCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: HerdrSpacing.space8,
                  children: [
                    const HerdrChip(label: 'NO KEYS'),
                    Text(
                      'Add an SSH private key',
                      style: context.herdrTheme.monoBody,
                    ),
                    const Text(
                      'Keys are stored encrypted in your device Keychain/Keystore '
                      'and can be reused across any host profile.',
                    ),
                    HerdrPrimaryButton(
                      label: 'GENERATE ED25519 KEY',
                      onPressed: () => open('/keys/generate'),
                    ),
                    HerdrSecondaryButton(
                      label: 'IMPORT KEY',
                      onPressed: () => open('/keys/import'),
                    ),
                  ],
                ),
              ),
            for (final key in load.keys)
              Builder(
                builder: (context) {
                  final count = keyHosts(controller, key.id).length;
                  return HerdrCliRow(
                    title: key.name,
                    tone: HerdrTone.neutral,
                    leadingChips: [
                      HerdrChip(
                        label: keyTypeLabel(key),
                        tone: key.keyType == 'ssh-ed25519'
                            ? HerdrTone.accent
                            : HerdrTone.neutral,
                      ),
                    ],
                    trailingTitleChips: [
                      HerdrChip(
                        label: keyPolicyLabel(key),
                        tone: switch (key) {
                          SshKeyEntry(isEncrypted: false) => HerdrTone.neutral,
                          SshKeyEntry(hasStoredPassphrase: true) =>
                            HerdrTone.ok,
                          _ => HerdrTone.warn,
                        },
                      ),
                      HerdrChip(
                        label: count == 0
                            ? 'UNUSED'
                            : '$count HOST${count == 1 ? '' : 'S'}',
                      ),
                    ],
                    meta: key.fingerprintSha256,
                    subtitle: keyOriginLabel(key),
                    trailing: const Text('›'),
                    onTap: () => open(keyDetailRoute(key.id)),
                  );
                },
              ),
          ],
        ],
      );
    },
  );
}
