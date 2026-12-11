import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../design_system/design_system.dart';
import '../models/models.dart';
import '../storage/storage.dart';
import 'key_vault_layout.dart';
import 'machine_formatting.dart';
import 'machine_shell_controller.dart';

class KeyDetailScreen extends StatefulWidget {
  const KeyDetailScreen({
    super.key,
    required this.controller,
    required this.keyId,
    this.justGenerated = false,
    this.onDone,
    this.onManageHosts,
  });

  final MachineShellController controller;
  final String keyId;
  final bool justGenerated;
  final VoidCallback? onDone;
  final VoidCallback? onManageHosts;

  @override
  State<KeyDetailScreen> createState() => _KeyDetailScreenState();
}

class _KeyDetailScreenState extends State<KeyDetailScreen> {
  String? _draftName;
  String? _nameError;
  String? _error;
  bool _busy = false;
  bool _publicKeyCopied = false;

  Future<void> _rename(SshKeyEntry key) async {
    if (_busy) return;
    setState(() {
      _nameError = null;
      _error = null;
      _busy = true;
    });
    try {
      final name = validatedKeyName(
        widget.controller,
        _draftName ?? key.name,
        currentKeyId: key.id,
      );
      await widget.controller.renameKey(key.id, name);
      _draftName = null;
    } on FormatException catch (error) {
      if (mounted) setState(() => _nameError = error.message);
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = keyErrorMessage(error, 'Could not rename the SSH key.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(SshKeyEntry key) async {
    try {
      await Clipboard.setData(ClipboardData(text: key.publicKeyAuthorized));
      if (mounted) setState(() => _publicKeyCopied = true);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not copy the public key.');
    }
  }

  Future<void> _forgetPassphrase(SshKeyEntry key) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await widget.controller.updatePassphrasePolicy(key.id, remember: false);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = keyErrorMessage(
            error,
            'Could not forget the passphrase.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _promptPassphrase(SshKeyEntry key) =>
      HerdrModalDialog.show<void>(
        context: context,
        builder: (_) => _PassphraseDialog(
          title: key.hasStoredPassphrase
              ? 'CHANGE SAVED PASSPHRASE'
              : 'SAVE KEY PASSPHRASE',
          onSave: (secret) => widget.controller.updatePassphrasePolicy(
            key.id,
            remember: true,
            passphrase: secret,
          ),
        ),
      );

  Future<void> _delete(SshKeyEntry key) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.controller.checkKeyDeletion(key.id);
      if (!mounted) return;
      final confirmed = await HerdrModalDialog.show<bool>(
        context: context,
        builder: (context) => HerdrModalDialog(
          title: 'DELETE SSH KEY?',
          destructive: true,
          semanticLabel: 'Irreversible: delete SSH key',
          actions: [
            HerdrSecondaryButton(
              label: 'CANCEL',
              onPressed: () => Navigator.pop(context, false),
            ),
            HerdrDangerButton(
              label: 'DELETE KEY',
              onPressed: () => Navigator.pop(context, true),
            ),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: HerdrSpacing.space8,
            children: [
              Text(
                'Permanently remove ${key.name} from the Key Vault? '
                'No saved host profiles reference this key.',
              ),
              HerdrMonoBox(text: key.fingerprintSha256),
            ],
          ),
        ),
      );
      if (!mounted || confirmed != true) return;
      await widget.controller.deleteKey(key.id);
      if (mounted) _finish();
    } on KeyInUseException catch (error) {
      if (mounted) {
        final referencedMessage =
            '${key.name} is currently referenced by saved host profiles. '
            'Reassign or remove those hosts first:';
        await _showDeletionBlocked(
          [
            if (error.hasQuarantinedReferences)
              'An unreadable saved host may reference this key.',
            if (error.referencingProfiles.isNotEmpty) referencedMessage,
          ].join('\n'),
          hosts: [
            for (final host in error.referencingProfiles)
              '${host.name} (${host.username}@${host.hostPortKey})',
            ...error.quarantinedNames,
          ],
        );
      }
    } on StorageCorruptException {
      if (mounted) {
        await _showDeletionBlocked(
          'The saved hosts cannot be read. Repair the host store before deleting keys.',
        );
      }
    } on StorageUnavailableException {
      if (mounted) {
        await _showDeletionBlocked(
          'The saved hosts are locked. Unlock the host store before deleting keys.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = keyErrorMessage(error, 'Could not delete the SSH key.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showDeletionBlocked(
    String message, {
    List<String> hosts = const [],
  }) async {
    final manage = await HerdrModalDialog.show<bool>(
      context: context,
      builder: (context) => HerdrModalDialog(
        title: 'KEY IN USE — CANNOT DELETE',
        destructive: true,
        semanticLabel: 'Blocked: key in use, cannot delete',
        actions: [
          HerdrSecondaryButton(
            label: 'OK',
            onPressed: () => Navigator.pop(context, false),
          ),
          HerdrPrimaryButton(
            label: 'MANAGE HOSTS',
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: HerdrSpacing.space8,
          children: [
            Text(message),
            if (hosts.isNotEmpty)
              HerdrMonoBox(text: hosts.map((host) => '• $host').join('\n')),
          ],
        ),
      ),
    );
    if (manage == true && mounted) {
      final open = widget.onManageHosts;
      if (open != null) {
        open();
        return;
      }
      final navigator = Navigator.of(context);
      var foundHosts = false;
      navigator.popUntil((route) {
        foundHosts = route.settings.name == '/hosts/manage';
        return foundHosts || route.isFirst;
      });
      if (!foundHosts) navigator.pushReplacementNamed('/hosts/manage');
    }
  }

  void _finish() {
    final done = widget.onDone;
    if (done != null) {
      done();
    } else {
      leaveKeyPage(context, '/keys');
    }
  }

  Widget _publicKey(SshKeyEntry key) => HerdrFormSection(
    title: 'PUBLIC KEY (AUTHORIZED_KEYS)',
    spacing: HerdrSpacing.space12,
    children: [
      HerdrMonoBox(text: key.publicKeyAuthorized),
      HerdrPrimaryButton(
        label: 'COPY PUBLIC KEY',
        expanded: true,
        onPressed: () => _copy(key),
      ),
      if (_publicKeyCopied)
        Semantics(liveRegion: true, child: const Text('Public key copied.')),
    ],
  );

  Widget _metadata(SshKeyEntry key, {required bool generated}) {
    return HerdrKeyValueList(
      rows: [
        HerdrKeyValueRow(
          label: 'Key Type',
          value: key.keyType,
          monospaceValue: true,
        ),
        if (!generated) ...[
          HerdrKeyValueRow(label: 'Origin', value: keyDetailOriginLabel(key)),
          HerdrKeyValueRow(
            label: 'Created',
            value: formatKeyCreated(key.createdAt),
          ),
        ],
        HerdrKeyValueRow(
          label: 'Fingerprint',
          value: key.fingerprintSha256,
          monospaceValue: true,
        ),
        HerdrKeyValueRow(
          label: 'Passphrase',
          value: keyDetailPassphraseLabel(key),
        ),
        if (!generated)
          HerdrKeyValueRow(
            label: 'Used By',
            value: keyUsageSummary(widget.controller, key.id),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final load = controller.keyLoad;
      final key = load.keys.where((key) => key.id == widget.keyId).firstOrNull;
      if (key == null) {
        return KeyVaultPage(
          title: 'SSH KEY',
          banners: [
            if (!controller.isLoading)
              KeyVaultError(switch (load.status) {
                AuthStoreStatus.corrupt => 'The SSH key vault is corrupted.',
                AuthStoreStatus.locked => 'Keychain / Keystore is locked.',
                _ => 'This SSH key is unavailable.',
              }),
          ],
          children: [
            if (controller.isLoading)
              const Center(child: CircularProgressIndicator()),
          ],
        );
      }

      final generated =
          widget.justGenerated && key.origin == SshKeyOrigin.generatedEd25519;
      return KeyVaultPage(
        title: 'KEY: ${key.name}',
        banners: [
          if (_error case final error?) KeyVaultError(error),
          if (generated)
            const HerdrBanner(
              inset: 12,
              tone: HerdrTone.ok,
              title: 'KEY GENERATED & SAVED',
              message: 'Your Ed25519 key is stored in the Keychain / Keystore.',
            ),
        ],
        footerActions: [
          if (generated) ...[
            HerdrSecondaryButton(
              label: 'DONE',
              expanded: true,
              onPressed: _finish,
            ),
            HerdrPrimaryButton(
              label: 'USE IN NEW HOST',
              expanded: true,
              onPressed: () =>
                  Navigator.of(context)
                      .pushNamed('/hosts/new', arguments: key.id),
            ),
          ],
        ],
        children: [
          if (generated) ...[
            const Text(
              'Add the public key to ~/.ssh/authorized_keys on your server.',
            ),
            _publicKey(key),
            _metadata(key, generated: true),
          ] else ...[
            _metadata(key, generated: false),
            HerdrFormSection(
              title: 'IDENTITY',
              spacing: HerdrSpacing.space12,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: HerdrTextField(
                        key: ValueKey(key.name),
                        label: 'Key Name',
                        required: true,
                        initialValue: _draftName ?? key.name,
                        onChanged: (value) => _draftName = value,
                        errorText: _nameError,
                        enabled: !_busy,
                      ),
                    ),
                    const SizedBox(width: HerdrSpacing.space8),
                    HerdrSecondaryButton(
                      label: 'RENAME',
                      onPressed: _busy ? null : () => _rename(key),
                    ),
                  ],
                ),
              ],
            ),
            _publicKey(key),
            if (key.isEncrypted)
              HerdrFormSection(
                title: 'PASSPHRASE POLICY',
                spacing: HerdrSpacing.space12,
                children: [
                  HerdrSecondaryButton(
                    label: key.hasStoredPassphrase
                        ? 'CHANGE SAVED PASSPHRASE'
                        : 'SAVE PASSPHRASE',
                    expanded: true,
                    onPressed: _busy ? null : () => _promptPassphrase(key),
                  ),
                  if (key.hasStoredPassphrase)
                    HerdrSecondaryButton(
                      label: 'FORGET SAVED PASSPHRASE',
                      expanded: true,
                      onPressed: _busy ? null : () => _forgetPassphrase(key),
                    ),
                ],
              ),
            HerdrDangerOutlineButton(
              label: 'DELETE KEY',
              expanded: true,
              onPressed: _busy ? null : () => _delete(key),
            ),
          ],
        ],
      );
    },
  );
}

class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog({required this.title, required this.onSave});
  final String title;
  final Future<void> Function(String) onSave;

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final _passphrase = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await widget.onSave(_passphrase.text);
      if (!mounted) return;
      _passphrase.clear();
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = keyErrorMessage(error, 'Could not save the passphrase.');
      });
    }
  }

  @override
  Widget build(BuildContext context) => HerdrModalDialog(
    title: widget.title,
    semanticLabel: 'Keychain: ${widget.title}',
    actions: [
      HerdrSecondaryButton(
        label: 'CANCEL',
        onPressed: _busy ? null : () => Navigator.of(context).pop(),
      ),
      HerdrPrimaryButton(
        label: 'VERIFY & SAVE',
        onPressed: _busy ? null : _save,
      ),
    ],
    child: HerdrTextField(
      label: 'Key Passphrase',
      controller: _passphrase,
      allowVisibilityToggle: true,
      errorText: _error,
      enabled: !_busy,
    ),
  );
}
