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
  SshKeyParseErrorKind? _sourceKind;
  String? _error;

  /// Kind of the parse failure behind [_error]; null for storage, picker and
  /// emptiness errors, which only the banner reports.
  SshKeyParseErrorKind? _errorKind;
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
      _sourceKind = null;
      _error = null;
      _errorKind = null;
      _filePem = null;
      _fileSummary = null;
    });
  }

  void _inspectPaste(String pem) {
    setState(() {
      _error = null;
      _errorKind = null;
      _isEncrypted = false;
      _sourceError = null;
      _sourceKind = null;
      if (pem.length > SshKeyCryptoService.maxPemBytes ||
          pem.trim().isNotEmpty) {
        try {
          _isEncrypted = _crypto.isEncryptedPem(pem);
        } on SshKeyParseException catch (error) {
          _sourceError = error.message;
          _sourceKind = error.kind;
          if (_sourceError == _tooLarge) {
            _paste.clear();
            _error = _sourceError;
            _errorKind = error.kind;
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
        _sourceKind = null;
        _error = null;
        _errorKind = null;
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
        _sourceKind = error is SshKeyParseException ? error.kind : null;
        _error = _sourceError;
        _errorKind = _sourceKind;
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
      _errorKind = _sourceError != null ? _sourceKind : null;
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
        _errorKind = error is SshKeyParseException ? error.kind : null;
        _error = keyErrorMessage(
          error,
          'Could not verify and save the SSH key.',
        );
      });
    }
  }

  bool get _legacySec1 =>
      _errorKind == SshKeyParseErrorKind.unsupportedOrCorrupt &&
      (_error?.contains('legacy SEC1') ?? false);

  /// Short field error under the PEM box (`NAV.html` `AUT-KEY-IMPORT-ERROR`),
  /// for real PEM parse failures only; the banner keeps the full message.
  String? get _pemFieldError {
    if (_error == _tooLarge) return 'EXCEEDS 64 KiB';
    return switch (_errorKind) {
      SshKeyParseErrorKind.unsupportedOrCorrupt ||
      SshKeyParseErrorKind.excessiveKdfRounds =>
        _legacySec1 ? 'ENCRYPTED LEGACY SEC1 EC' : 'UNSUPPORTED OR CORRUPT KEY',
      _ => null,
    };
  }

  String? get _passphraseFieldError => switch (_errorKind) {
    SshKeyParseErrorKind.wrongPassphrase => 'Incorrect passphrase',
    SshKeyParseErrorKind.passphraseRequired => 'Passphrase required',
    _ => null,
  };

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
          KeyVaultError(
            error,
            title: _legacySec1
                ? 'UNSUPPORTED FORMAT · ENCRYPTED LEGACY SEC1 EC'
                : 'IMPORT ERROR',
          ),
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
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const HerdrFieldLabel('Private Key File'),
                  const SizedBox(height: HerdrSpacing.space8),
                  HerdrSecondaryButton(
                    label: 'CHOOSE KEY FILE',
                    expanded: true,
                    onPressed: _busy ? null : _chooseFile,
                  ),
                  if (_fileSummary != null) ...[
                    const SizedBox(height: HerdrSpacing.space8),
                    HerdrReadOnlyBadge(
                      label: _fileSummary!,
                      badgeText: _isEncrypted ? 'ENCRYPTED' : null,
                      badgeTone: HerdrTone.warn,
                    ),
                  ],
                ],
              ),
              name,
            ] else ...[
              name,
              HerdrTextField(
                label: 'Private Key PEM',
                required: true,
                trailingTag: 'MAX 64 KiB',
                errorText: _pemFieldError,
                hintText: 'Supports OpenSSH PEM (unencrypted or aes256-ctr + bcrypt encrypted), PKCS#1 RSA, and SEC1 EC.',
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
                errorText: _passphraseFieldError,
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
