import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../crypto/ssh_key_crypto_service.dart';
import '../design_system/design_system.dart';
import '../models/models.dart';
import 'key_file_picker.dart';
import 'key_vault_layout.dart';
import 'machine_shell_controller.dart';

class KeyImportScreen extends StatefulWidget {
  const KeyImportScreen({
    super.key,
    required this.controller,
    required this.picker,
    this.startWithFile = false,
  });

  final MachineShellController controller;
  final KeyFilePicker picker;
  final bool startWithFile;

  @override
  State<KeyImportScreen> createState() => _KeyImportScreenState();
}

class _KeyImportScreenState extends State<KeyImportScreen> {
  static const _crypto = SshKeyCryptoService();
  static const _tooLarge = 'Private key exceeds 64 KiB limit.';
  final _name = TextEditingController();
  final _paste = TextEditingController();
  final _passphrase = TextEditingController();
  late bool _fromFile = widget.startWithFile;
  bool _isEncrypted = false;
  bool _remember = true;
  bool _busy = false;
  String? _sourceError;
  String? _error;
  String? _nameError;
  String? _filePem;
  String? _fileSummary;
  Key? _filePassphraseKey;

  @override
  void dispose() {
    _name.dispose();
    _paste.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  void _switchMode(int index) {
    final fromFile = index == 1;
    if (_fromFile == fromFile) return;
    _paste.clear();
    _passphrase.clear();
    setState(() {
      _fromFile = fromFile;
      _isEncrypted = false;
      _sourceError = null;
      _error = null;
      _filePem = null;
      _fileSummary = null;
    });
  }

  void _inspectPaste(String pem) {
    setState(() {
      _error = null;
      _isEncrypted = false;
      _sourceError = null;
      if (pem.length > SshKeyCryptoService.maxPemBytes ||
          pem.trim().isNotEmpty) {
        try {
          _isEncrypted = _crypto.isEncryptedPem(pem);
        } on SshKeyParseException catch (error) {
          _sourceError = error.message;
          if (_sourceError == _tooLarge) {
            _paste.clear();
            _error = _sourceError;
          }
        }
      }
      if (!_isEncrypted) _passphrase.clear();
    });
  }

  Future<void> _chooseFile() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final picked = await widget.picker.pick();
      if (!mounted || picked == null) return;
      final (name: filename, :bytes) = picked;
      if (bytes.length > SshKeyCryptoService.maxPemBytes) {
        throw const KeyFilePickerException(_tooLarge);
      }
      final String pem;
      try {
        pem = utf8.decode(bytes, allowMalformed: false);
      } on FormatException {
        throw const KeyFilePickerException(
          'Selected file is not a valid UTF-8 text key file.',
        );
      }
      final encrypted = _crypto.isEncryptedPem(pem);
      _passphrase.clear();
      setState(() {
        _filePem = pem;
        _fileSummary = '$filename · ${bytes.length} B · UTF-8';
        _filePassphraseKey = UniqueKey();
        _isEncrypted = encrypted;
        _sourceError = null;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      _passphrase.clear();
      setState(() {
        _filePem = null;
        _fileSummary = null;
        _isEncrypted = false;
        _sourceError = keyErrorMessage(
          error,
          'Could not read the selected key file.',
        );
        _error = _sourceError;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    String? name;
    String? nameError;
    try {
      name = validatedKeyName(widget.controller, _name.text);
    } on FormatException catch (error) {
      nameError = error.message;
    }
    final pem = _fromFile ? _filePem : _paste.text;
    final sourceError =
        _sourceError ??
        (pem == null || pem.trim().isEmpty
            ? (_fromFile
                  ? 'Choose a private key file.'
                  : 'Paste a private key.')
            : null);
    setState(() {
      _nameError = nameError;
      _error = sourceError;
      _busy = name != null && sourceError == null;
    });
    if (!_busy) return;
    final passphrase = _passphrase.text;
    try {
      final key = await _crypto.parse(
        pem!,
        passphrase: _isEncrypted && passphrase.isNotEmpty ? passphrase : null,
      );
      if (!mounted) return;
      final entry = await widget.controller.saveNewKey(
        name: name!,
        key: key,
        origin: _fromFile
            ? SshKeyOrigin.importedFile
            : SshKeyOrigin.importedPaste,
        storedPassphrase: _remember && key.isEncrypted ? passphrase : null,
      );
      if (!mounted) return;
      _paste.clear();
      _passphrase.clear();
      _filePem = null;
      Navigator.of(context).pushReplacementNamed(keyDetailRoute(entry.id));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = keyErrorMessage(
          error,
          'Could not verify and save the SSH key.',
        );
      });
    }
  }

  /// Short field error under the PEM box (`NAV.html` `AUT-KEY-IMPORT-ERROR`);
  /// the banner above keeps the full message.
  String? _pemFieldError(String message) {
    if (message == 'Paste a private key.') return null;
    return message.contains('legacy SEC1')
        ? 'ENCRYPTED LEGACY SEC1 EC'
        : 'UNSUPPORTED OR CORRUPT KEY';
  }

  @override
  Widget build(BuildContext context) {
    final name = HerdrTextField(
      label: 'Key Name',
      required: true,
      controller: _name,
      errorText: _nameError,
      enabled: !_busy,
    );
    return KeyVaultPage(
      title: 'IMPORT KEY',
      banners: [
        if (_error case final error?)
          KeyVaultError(error, title: 'IMPORT ERROR'),
      ],
      footerActions: [
        HerdrPrimaryButton(
          label: 'VERIFY & SAVE KEY',
          expanded: true,
          onPressed: _busy ? null : _save,
        ),
      ],
      children: [
        HerdrSegmentedControl(
          labels: const ['PASTE PEM', 'IMPORT FILE'],
          selectedIndex: _fromFile ? 1 : 0,
          onChanged: _busy ? null : _switchMode,
        ),
        HerdrFormSection(
          title: _fromFile ? 'FILE SOURCE' : 'KEY MATERIAL',
          spacing: HerdrSpacing.space12,
          children: [
            if (_fromFile) ...[
              HerdrSelectField(
                label: 'CHOOSE KEY FILE',
                value: _fileSummary ?? 'Select a private key file',
                statusLabel: _isEncrypted ? 'ENCRYPTED' : null,
                statusTone: HerdrTone.warn,
                onPressed: _busy ? null : _chooseFile,
              ),
              name,
            ] else ...[
              name,
              HerdrTextField(
                label: 'Private Key PEM',
                required: true,
                trailingTag: 'MAX 64 KiB',
                errorText: _error == null ? null : _pemFieldError(_error!),
                hintText: 'Paste a private key (64 KiB maximum)',
                controller: _paste,
                minLines: 4,
                maxLines: 8,
                sensitive: true,
                enabled: !_busy,
                onChanged: _inspectPaste,
              ),
            ],
            if (_isEncrypted) ...[
              HerdrTextField(
                key: _fromFile ? _filePassphraseKey : null,
                label: 'Passphrase',
                controller: _passphrase,
                allowVisibilityToggle: true,
                enabled: !_busy,
              ),
              HerdrSwitch(
                title: 'Remember passphrase in Keychain/Keystore',
                value: _remember,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _remember = value),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
