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
        semanticLabel: 'Irreversible: confirm vault reset',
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
      void open(String route) => Navigator.of(context).pushNamed(route);
      final tokens = context.herdrTheme;
      return KeyVaultPage(
        hostBack: true,
        padded: false,
        title: load.status.isBlocked
            ? 'SSH KEYS'
            : 'SSH KEYS (${load.keys.length})',
        banners: [
          if (_error case final error?) KeyVaultError(error),
          if (!controller.isLoading && load.status == AuthStoreStatus.corrupt)
            HerdrBanner(
              inset: 12,
              tone: HerdrTone.danger,
              title: 'KEY VAULT CORRUPTED (FAIL-CLOSED)',
              message:
                  'The key vault cannot be read. SSH key authentication is '
                  'blocked until the vault is reset.',
              actions: [
                HerdrInlineCliButton(
                  label: 'RESET KEY VAULT',
                  variant: HerdrInlineCliButtonVariant.danger,
                  minHeight: isHerdrLandscape(context) ? 28 : 32,
                  onPressed: _busy ? null : _resetVault,
                ),
              ],
            )
          else if (!controller.isLoading &&
              load.status == AuthStoreStatus.locked)
            HerdrBanner(
              inset: 12,
              tone: HerdrTone.warn,
              title: 'KEYCHAIN / KEYSTORE LOCKED',
              message:
                  'Unlock your device or signing store, then retry reading '
                  'the key vault.',
              actions: [
                HerdrInlineCliButton(
                  label: 'RETRY READ',
                  variant: HerdrInlineCliButtonVariant.accent,
                  minHeight: isHerdrLandscape(context) ? 28 : 32,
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
              !controller.keysErrorDismissed)
            HerdrBanner(
              inset: 12,
              tone: HerdrTone.warn,
              title: 'KEY VAULT WARNING (KEYS-ERROR)',
              message:
                  'Skipped ${load.quarantinedCount} unreadable key '
                  'record${load.quarantinedCount == 1 ? '' : 's'}.',
              actions: [
                HerdrSecondaryButton(
                  label: 'DISMISS',
                  onPressed: controller.dismissKeysError,
                ),
              ],
            ),
        ],
        footerActions: [
          ...clearSecretsAction(
            controller,
            onPressed: _busy
                ? null
                : () => _run(
                    controller.clearSessionSecrets,
                    'Could not clear session secrets.',
                  ),
          ),
          if (canUseKeys) ...[
            HerdrSecondaryButton(
              label: 'IMPORT KEY',
              expanded: true,
              onPressed: () => open('/keys/import'),
            ),
            HerdrPrimaryButton(
              label: '+ GENERATE KEY',
              expanded: true,
              onPressed: () => open('/keys/generate'),
            ),
          ],
        ],
        children: [
          if (controller.isLoading)
            const Padding(
              padding: EdgeInsets.all(HerdrSpacing.space12),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (load.status.isBlocked)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                HerdrSpacing.space12,
                0,
                HerdrSpacing.space12,
                HerdrSpacing.space12,
              ),
              child: HerdrCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: HerdrSpacing.space12,
                  children: [
                    if (load.status == AuthStoreStatus.corrupt)
                      const HerdrChip(label: 'BLOCKED', tone: HerdrTone.danger),
                    Text(
                      load.status == AuthStoreStatus.corrupt
                          ? 'Private-key hosts paused'
                          : 'Non-destructive hold',
                      style: tokens.monoL.copyWith(
                        color: tokens.fg,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      load.status == AuthStoreStatus.corrupt
                          ? 'No data was wiped automatically. Tailscale SSH and '
                                'Password hosts remain unaffected while the Key '
                                'Vault is blocked.'
                          : 'Your stored keys remain intact. Key-based '
                                'connections are temporarily gated until secure '
                                'storage can be read.',
                      style: tokens.textM.copyWith(
                        color: tokens.muted,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (canUseKeys) ...[
            if (load.keys.isEmpty)
              Padding(
                padding: const EdgeInsets.all(HerdrSpacing.space12),
                child: HerdrCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: HerdrSpacing.space12,
                    children: [
                      const HerdrChip(label: 'NO KEYS'),
                      Text(
                        'Add an SSH private key',
                        style: tokens.monoL.copyWith(
                          color: tokens.fg,
                          height: 1.3,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Keys are stored encrypted in your device '
                        'Keychain/Keystore and can be reused across any host '
                        'profile.',
                        style: tokens.textM.copyWith(
                          color: tokens.muted,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            for (final key in load.keys)
              HerdrCliRow(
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
                      SshKeyEntry(hasStoredPassphrase: true) => HerdrTone.ok,
                      _ => HerdrTone.warn,
                    },
                  ),
                  HerdrChip(label: keyUsageLabel(controller, key.id)),
                ],
                meta: key.fingerprintSha256,
                subtitle: keyOriginLabel(key),
                trailing: const HerdrRowChevron(),
                onTap: () => open(keyDetailRoute(key.id)),
              ),
          ],
        ],
      );
    },
  );
}
