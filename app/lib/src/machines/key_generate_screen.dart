import 'package:material_ui/material_ui.dart';

import '../crypto/ssh_key_crypto_service.dart';
import '../design_system/design_system.dart';
import '../models/models.dart';
import 'key_vault_layout.dart';
import 'machine_shell_controller.dart';

class KeyGenerateScreen extends StatefulWidget {
  const KeyGenerateScreen({super.key, required this.controller});
  final MachineShellController controller;

  @override
  State<KeyGenerateScreen> createState() => _KeyGenerateScreenState();
}

class _KeyGenerateScreenState extends State<KeyGenerateScreen> {
  final _name = TextEditingController();
  final _passphrase = TextEditingController();
  final _confirm = TextEditingController();
  final _comment = TextEditingController(text: 'herdr-anywhere');
  bool _remember = true;
  bool _busy = false;
  String? _nameError;
  String? _confirmError;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _passphrase.dispose();
    _confirm.dispose();
    _comment.dispose();
    super.dispose();
  }

  Future<void> _generate() async {
    if (_busy) return;
    final passphrase = _passphrase.text;
    String? name;
    String? nameError;
    try {
      name = validatedKeyName(widget.controller, _name.text);
    } on FormatException catch (error) {
      nameError = error.message;
    }
    final confirmError = passphrase == _confirm.text
        ? null
        : 'Passphrases do not match.';
    setState(() {
      _nameError = nameError;
      _confirmError = confirmError;
      _error = null;
      _busy = name != null && confirmError == null;
    });
    if (!_busy) return;
    try {
      final key = await const SshKeyCryptoService().generateEd25519(
        passphrase: passphrase.isEmpty ? null : passphrase,
        comment: _comment.text,
      );
      if (!mounted) return;
      final entry = await widget.controller.saveNewKey(
        name: name!,
        key: key,
        origin: SshKeyOrigin.generatedEd25519,
        storedPassphrase: _remember && key.isEncrypted ? passphrase : null,
      );
      if (!mounted) return;
      _passphrase.clear();
      _confirm.clear();
      Navigator.of(context)
          .pushReplacementNamed(keyDetailRoute(entry.id), arguments: true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = keyErrorMessage(
          error,
          'Could not generate and save the SSH key.',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) => KeyVaultPage(
    title: 'GENERATE ED25519',
    banners: [if (_error case final error?) KeyVaultError(error)],
    footerActions: [
      HerdrPrimaryButton(
        label: 'GENERATE KEY',
        expanded: true,
        onPressed: _busy ? null : _generate,
      ),
    ],
    children: [
      HerdrFormSection(
        title: 'KEY',
        spacing: HerdrSpacing.space12,
        children: [
          HerdrTextField(
            label: 'Key Name',
            required: true,
            hintText: '1–64 chars, case-insensitive unique across saved keys.',
            controller: _name,
            errorText: _nameError,
            enabled: !_busy,
          ),
          const HerdrReadOnlyBadge(
            fieldLabel: 'Algorithm',
            label: 'ssh-ed25519',
            badgeText: 'CSPRNG',
            badgeTone: HerdrTone.accent,
          ),
          HerdrTextField(
            label: 'Comment',
            controller: _comment,
            enabled: !_busy,
          ),
        ],
      ),
      HerdrFormSection(
        title: 'PASSPHRASE',
        spacing: HerdrSpacing.space12,
        children: [
          HerdrTextField(
            label: 'Passphrase',
            hintText: 'Optional',
            controller: _passphrase,
            enabled: !_busy,
            allowVisibilityToggle: true,
            onChanged: (_) => setState(() {}),
          ),
          HerdrTextField(
            label: 'Confirm Passphrase',
            controller: _confirm,
            enabled: !_busy,
            allowVisibilityToggle: true,
            errorText: _confirmError,
          ),
          HerdrSwitch(
            title: 'Remember passphrase in Keychain/Keystore',
            value: _remember,
            onChanged: _busy || _passphrase.text.isEmpty
                ? null
                : (value) => setState(() => _remember = value),
          ),
        ],
      ),
    ],
  );
}
