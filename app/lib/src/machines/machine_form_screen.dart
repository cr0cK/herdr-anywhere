/// Add / Edit Machine screen (`/machines/new`, `/machines/:id/edit`)
/// per `SSH.md` §5, §6, and §7.2.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart' show AuthStoreStatus;
import 'package:herdr_anywhere/src/transport/transport.dart'
    hide ProbeModalBridge;
import 'package:material_ui/material_ui.dart';

import 'machine_formatting.dart';
import 'machine_shell_controller.dart';
import 'security_modals.dart';

/// Form screen for creating or editing a [MachineProfile] with inline
/// validation, isolated `Test Connection` probes, staged TOFU trust, and
/// profile deletion.
class MachineFormScreen extends StatefulWidget {
  const MachineFormScreen({
    super.key,
    required this.controller,
    this.existingProfile,
    this.initialKeyId,
    this.onOpenFeedForHost,
    this.onResetToMachines,
  });

  final MachineShellController controller;
  final MachineProfile? existingProfile;
  final String? initialKeyId;
  final void Function(String machineId)? onOpenFeedForHost;
  final VoidCallback? onResetToMachines;

  bool get isEditing => existingProfile != null;

  @override
  State<MachineFormScreen> createState() => _MachineFormScreenState();
}

class _MachineFormScreenState extends State<MachineFormScreen> {
  late final String _draftId =
      widget.existingProfile?.id ?? MachineProfile.generateUuidV4();
  late final TextEditingController _nameController;
  late final TextEditingController _hostController;
  late final TextEditingController _usernameController;
  late final TextEditingController _portController;
  final _passwordController = TextEditingController();
  late final TextEditingController _sessionNameController;
  late final TextEditingController _customSocketController;
  late bool _autoConnect;
  late AuthMode _authMode;
  late bool _rememberPassword;
  String? _keyId;
  bool _changingPassword = false;
  bool _pendingClearPassword = false;

  late bool _advancedExpanded;
  int _advancedSectionEpoch = 0;

  final GlobalKey _saveBannerKey = GlobalKey();
  final GlobalKey _nameFieldKey = GlobalKey();
  final GlobalKey _hostFieldKey = GlobalKey();
  final GlobalKey _usernameFieldKey = GlobalKey();
  final GlobalKey _portFieldKey = GlobalKey();
  final GlobalKey _passwordFieldKey = GlobalKey();
  final GlobalKey _keyFieldKey = GlobalKey();
  final GlobalKey _sessionFieldKey = GlobalKey();
  final GlobalKey _socketFieldKey = GlobalKey();

  String? _nameError;
  String? _hostError;
  String? _usernameError;
  String? _portError;
  String? _passwordError;
  String? _keyError;
  String? _sessionNameError;
  String? _customSocketError;
  String? _hostWarningHint;

  TestConnectionHandle? _activeProbe;
  String? _probeTargetSettingsKey;
  String? _testedSettingsKey;
  StreamSubscription<HostKeyChallenge>? _probeTofuSub;
  StreamSubscription<AuthCheckRequired>? _probeAuthSub;
  StreamSubscription<CredentialChallenge>? _probeCredentialSub;
  StreamSubscription<TestConnectionSubStageChanged>? _probeSubStageSub;
  bool _probeModalOpen = false;

  TestConnectionResult? _testResult;
  HerdrTransportError? _testError;
  String? _saveErrorMessage;
  bool _isSaving = false;
  bool _isMutatingPin = false;

  bool get _isTesting => _activeProbe != null;
  bool get _isBusy => _isTesting || _isSaving || _isMutatingPin;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingProfile;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _hostController = TextEditingController(text: existing?.host ?? '');
    _usernameController = TextEditingController(text: existing?.username ?? '');
    _portController = TextEditingController(text: '${existing?.port ?? 22}');
    _authMode =
        existing?.authMode ??
        (widget.initialKeyId == null
            ? AuthMode.tailscaleSsh
            : AuthMode.privateKey);
    _keyId = existing?.keyId ?? widget.initialKeyId;
    _rememberPassword = existing?.authMode == AuthMode.password
        ? existing!.rememberPassword
        : true;
    _sessionNameController = TextEditingController(
      text: existing?.sessionName ?? '',
    );
    _customSocketController = TextEditingController(
      text: existing?.customSocketPath ?? '',
    );
    _autoConnect = existing?.autoConnect ?? true;
    _advancedExpanded = existing?.customSocketPath?.isNotEmpty ?? false;
    _updateHostWarningHint(_hostController.text);
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _releaseProbe()?.cancel();
    _nameController.dispose();
    _hostController.dispose();
    _usernameController.dispose();
    _portController.dispose();
    _passwordController.dispose();
    _sessionNameController.dispose();
    _customSocketController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _updateHostWarningHint(String rawHost) {
    _hostWarningHint = null;
    if (_authMode != AuthMode.tailscaleSsh) return;
    try {
      final normalized = parseAndValidateHost(rawHost);
      _hostWarningHint = normalized.warningHint;
    } on ModelValidationException {
      _hostWarningHint = null;
    }
  }

  bool get _isTestBlocked =>
      widget.controller.areAllConnectionsBlockedByKnownHosts ||
      widget.controller.machineLoad.isBlocked ||
      (_authMode == AuthMode.privateKey &&
          widget.controller.areKeyConnectionsBlocked) ||
      _isSavedPasswordTestBlocked;

  bool get _isSavedPasswordTestBlocked {
    final previous = widget.existingProfile;
    if (!widget.controller.areCredentialConnectionsBlocked ||
        _authMode != AuthMode.password ||
        previous == null ||
        previous.authMode != AuthMode.password ||
        !_rememberPassword ||
        _pendingClearPassword ||
        _changingPassword ||
        _overridePassword != null) {
      return false;
    }
    return !_connectionEndpointChanged;
  }

  int? get _draftPort => _authMode == AuthMode.tailscaleSsh
      ? 22
      : int.tryParse(_portController.text.trim(), radix: 10);

  bool get _connectionEndpointChanged {
    final previous = widget.existingProfile;
    if (previous == null) return false;
    try {
      return _authMode != previous.authMode ||
          _draftPort != previous.port ||
          parseAndValidateHost(_hostController.text).host != previous.host ||
          validateUsername(_usernameController.text) != previous.username;
    } on ModelValidationException {
      return true;
    }
  }

  bool get _passwordQuarantined =>
      widget.controller.credentialLoad.quarantinedMachineIds.contains(_draftId);

  bool get _hasStoredPassword =>
      widget.existingProfile?.authMode == AuthMode.password &&
      (_passwordQuarantined ||
          widget.controller.credentialLoad.savedMachineIds.contains(_draftId));

  String? get _overridePassword =>
      _authMode == AuthMode.password &&
          (!_hasStoredPassword || _changingPassword || _pendingClearPassword) &&
          _passwordController.text.isNotEmpty
      ? _passwordController.text
      : null;

  // Keep the clear intent available if the user cancels a typed replacement.
  bool get _effectivePendingClear =>
      _pendingClearPassword &&
      _overridePassword == null &&
      _testResult?.stagedPassword == null;

  static String _settingsKeyForProfile(MachineProfile p) =>
      '${p.sessionName ?? ''}\n${p.customSocketPath ?? ''}';

  String? _currentSettingsKey() {
    try {
      final session = validateSessionName(_sessionNameController.text) ?? '';
      final socket =
          validateCustomSocketPath(_customSocketController.text) ?? '';
      return '$session\n$socket';
    } on ModelValidationException {
      return null;
    }
  }

  void _onConnectionSettingsChanged({bool endpointOrSecretEdited = false}) {
    final nextSettingsKey = _currentSettingsKey();

    if (_isTesting &&
        (endpointOrSecretEdited ||
            nextSettingsKey != _probeTargetSettingsKey)) {
      _releaseProbe()?.cancel();
    }

    setState(() {
      _saveErrorMessage = null;
      if (endpointOrSecretEdited || nextSettingsKey != _testedSettingsKey) {
        _testResult = null;
        _testError = null;
        _testedSettingsKey = null;
      }
    });
  }

  void _onHostChanged(String value) {
    _hostError = null;
    _updateHostWarningHint(value);
    _onConnectionSettingsChanged(endpointOrSecretEdited: true);
  }

  void _scrollToKey(GlobalKey key) {
    FocusManager.instance.primaryFocus?.unfocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = key.currentContext;
      if (!mounted || ctx == null) return;
      unawaited(
        Scrollable.ensureVisible(ctx, duration: Duration.zero, alignment: 0.1),
      );
    });
  }

  MachineProfile? _validateAndBuildProfile() {
    String? nameErr;
    String? hostErr;
    String? usernameErr;
    String? sessionErr;
    String? socketErr;

    String? validName;
    NormalizedHost? validHost;
    String? validUsername;
    String? validSessionName;
    String? validSocketPath;
    final port = _draftPort;
    final portErr = port == null || port < 1 || port > 65535
        ? 'Port must be between 1 and 65535.'
        : null;
    final keyErr = _authMode == AuthMode.privateKey && _keyId == null
        ? 'Select an SSH key.'
        : null;
    final passwordErr =
        _authMode == AuthMode.password &&
            _changingPassword &&
            _overridePassword == null
        ? 'Enter a new password or cancel password change.'
        : null;

    try {
      validName = validateName(_nameController.text);
    } on ModelValidationException catch (e) {
      nameErr = e.message;
    }

    try {
      validHost = parseAndValidateHost(_hostController.text);
    } on ModelValidationException catch (e) {
      hostErr = e.message;
    }

    try {
      validUsername = validateUsername(_usernameController.text);
    } on ModelValidationException catch (e) {
      usernameErr = e.message;
    }

    try {
      validSessionName = validateSessionName(_sessionNameController.text);
    } on ModelValidationException catch (e) {
      sessionErr = e.message;
    }

    try {
      validSocketPath = validateCustomSocketPath(_customSocketController.text);
    } on ModelValidationException catch (e) {
      socketErr = e.message;
    }

    final shouldExpandAdvanced = socketErr != null && !_advancedExpanded;
    setState(() {
      _nameError = nameErr;
      _hostError = hostErr;
      _usernameError = usernameErr;
      _portError = portErr;
      _passwordError = passwordErr;
      _keyError = keyErr;
      _sessionNameError = sessionErr;
      _customSocketError = socketErr;
      _saveErrorMessage = null;
      if (shouldExpandAdvanced) {
        _advancedExpanded = true;
        _advancedSectionEpoch++;
      }
    });

    if (nameErr != null ||
        hostErr != null ||
        portErr != null ||
        usernameErr != null ||
        keyErr != null ||
        passwordErr != null ||
        sessionErr != null ||
        socketErr != null ||
        validName == null ||
        validHost == null ||
        validUsername == null) {
      final firstInvalidKey = nameErr != null
          ? _nameFieldKey
          : hostErr != null
          ? _hostFieldKey
          : portErr != null
          ? _portFieldKey
          : usernameErr != null
          ? _usernameFieldKey
          : keyErr != null
          ? _keyFieldKey
          : passwordErr != null
          ? _passwordFieldKey
          : sessionErr != null
          ? _sessionFieldKey
          : _socketFieldKey;
      _scrollToKey(firstInvalidKey);
      return null;
    }

    return MachineProfile.validated(
      id: _draftId,
      name: validName,
      host: validHost.host,
      port: port!,
      username: validUsername,
      authMode: _authMode,
      keyId: _authMode == AuthMode.privateKey ? _keyId : null,
      rememberPassword: _rememberPassword,
      sessionName: validSessionName,
      customSocketPath: validSocketPath,
      autoConnect: _autoConnect,
      createdAt: widget.existingProfile?.createdAt ?? widget.controller.now(),
      lastConnectedAt: widget.existingProfile?.lastConnectedAt,
    );
  }

  TestConnectionHandle? _releaseProbe() {
    final probe = _activeProbe;
    _activeProbe = null;
    _probeTargetSettingsKey = null;
    unawaited(_probeTofuSub?.cancel());
    _probeTofuSub = null;
    unawaited(_probeAuthSub?.cancel());
    _probeAuthSub = null;
    unawaited(_probeCredentialSub?.cancel());
    _probeCredentialSub = null;
    unawaited(_probeSubStageSub?.cancel());
    _probeSubStageSub = null;
    _probeModalOpen = false;
    return probe;
  }

  void _openUnifiedProbeModal({
    required MachineProfile candidate,
    required TestConnectionHandle handle,
    required ProbeModalBridge bridge,
  }) {
    if (_probeModalOpen || !mounted) return;
    _probeModalOpen = true;
    unawaited(
      showProbeSecurityModal(
        context: context,
        controller: widget.controller,
        candidateProfile: candidate,
        bridge: bridge,
        credentialBridge: handle.credentialBridge,
        probeFuture: handle.future,
        onCancelProbe: () {
          if (_activeProbe != handle) return;
          _releaseProbe()?.cancel();
          if (mounted) {
            setState(() {
              _testResult = null;
              _testError = null;
            });
          }
        },
      ).whenComplete(() {
        if (_activeProbe == handle) _probeModalOpen = false;
      }),
    );
  }

  Future<void> _onTestConnection() async {
    if (_isBusy || _isTestBlocked) {
      return;
    }
    final candidate = _validateAndBuildProfile();
    if (candidate == null) return;

    if (!widget.controller.transportPool.isActive) {
      setState(() {
        _testResult = null;
        _testError = const HerdrTransportError(
          kind: HerdrTransportErrorKind.disconnectedInFlight,
          message: 'Transport pool is unavailable.',
          isRetryable: false,
        );
      });
      return;
    }

    final suppressPassword =
        widget.isEditing &&
        (_effectivePendingClear ||
            _changingPassword ||
            !_rememberPassword ||
            _connectionEndpointChanged);
    final TestConnectionHandle handle;
    try {
      handle = widget.controller.startTestConnection(
        candidate,
        isEditing: widget.isEditing,
        suppressStoredAndCachedPassword: suppressPassword,
        overridePassword: _overridePassword,
      );
    } on HerdrTransportError catch (error) {
      setState(() => _testError = error);
      return;
    }
    final targetSettingsKey = _settingsKeyForProfile(candidate);
    setState(() {
      _activeProbe = handle;
      _probeTargetSettingsKey = targetSettingsKey;
      _probeModalOpen = false;
      _testResult = null;
      _testedSettingsKey = null;
      _testError = null;
      _saveErrorMessage = null;
    });

    final bridge = ProbeModalBridge();

    void showSnapshot(ProbeModalSnapshot snapshot) {
      bridge.update(snapshot);
      _openUnifiedProbeModal(
        candidate: candidate,
        handle: handle,
        bridge: bridge,
      );
    }

    _probeCredentialSub = handle.credentialBridge.challenges.listen((
      challenge,
    ) {
      if (mounted && _activeProbe == handle) {
        showSnapshot(ProbeModalSnapshot(credential: challenge));
      }
    });

    _probeTofuSub = widget.controller.transportPool.hostKeyChallenges.listen((
      challenge,
    ) {
      if (!mounted ||
          _activeProbe?.probeId != handle.probeId ||
          challenge.correlationId != handle.probeId ||
          challenge.handshakeId != handle.handshakeId) {
        return;
      }
      showSnapshot(ProbeModalSnapshot(tofu: challenge));
    });

    _probeAuthSub = widget.controller.transportPool.authCheckChallenges.listen((
      authChallenge,
    ) {
      if (!mounted ||
          _activeProbe?.probeId != handle.probeId ||
          authChallenge.correlationId != handle.probeId ||
          authChallenge.handshakeId != handle.handshakeId) {
        return;
      }
      showSnapshot(ProbeModalSnapshot(auth: authChallenge));
    });

    if (handle.credentialBridge.currentChallenge case final challenge?) {
      showSnapshot(ProbeModalSnapshot(credential: challenge));
    }

    _probeSubStageSub = widget.controller.transportPool.probeSubStages.listen((
      event,
    ) {
      if (!mounted ||
          _activeProbe?.probeId != handle.probeId ||
          event.probeId != handle.probeId ||
          event.handshakeId != handle.handshakeId) {
        return;
      }
      final prev = bridge.snapshot;
      // Only surface AUTH-CHECK-VERIFYING when the probe actually entered
      // Tailscale AUTH-CHECK (otherwise _verifyAfterAuth on normal TOFU
      // probes runs ping/subscribe invisibly without showing Tailscale check UI).
      if (prev.auth == null && !prev.verifying) {
        return;
      }
      bridge.update(
        ProbeModalSnapshot(
          auth: prev.auth,
          verifying: true,
          verifyingSubStage: event.subStage,
        ),
      );
    });

    try {
      final result = await handle.future;
      if (!mounted ||
          _activeProbe?.probeId != handle.probeId ||
          _currentSettingsKey() != targetSettingsKey) {
        return;
      }
      setState(() {
        _releaseProbe();
        _testResult = result;
        _testedSettingsKey = targetSettingsKey;
        _testError = null;
        if (result.stagedRememberPassword case final remember?) {
          _rememberPassword = remember;
          _pendingClearPassword = false;
        }
      });
    } on HerdrTransportError catch (e) {
      if (!mounted || _activeProbe != handle) return;
      setState(() {
        _releaseProbe();
        _testError = e;
      });
      if (e.kind == HerdrTransportErrorKind.knownHostStoreCorrupt ||
          e.kind == HerdrTransportErrorKind.storageUnavailable) {
        unawaited(widget.controller.refreshKnownHostsOnly());
      }
    } catch (_) {
      if (!mounted || _activeProbe != handle) return;
      setState(() {
        _releaseProbe();
        _testError = const HerdrTransportError(
          kind: HerdrTransportErrorKind.sshError,
          message: 'Connection test failed.',
          isRetryable: true,
        );
      });
    }
  }

  void _onCancelTest() {
    if (!_isTesting) return;
    _releaseProbe()?.cancel();
    setState(() {
      _testResult = null;
      _testError = null;
    });
  }

  Future<void> _onSave() async {
    if (_isBusy) return;
    final candidate = _validateAndBuildProfile();
    if (candidate == null) return;

    final staged =
        _testResult != null &&
            _testedSettingsKey == _settingsKeyForProfile(candidate)
        ? _testResult
        : null;

    final route = ModalRoute.of(context);
    setState(() {
      _isSaving = true;
      _saveErrorMessage = null;
    });
    try {
      final saveResult = await widget.controller.saveMachine(
        candidate,
        stagedTestResult: staged,
        pendingPassword: staged?.stagedPassword ?? _overridePassword,
        clearStoredPassword: _effectivePendingClear,
        stagedKeyPassphrase: staged?.stagedKeyPassphrase,
        stagedRememberKeyPassphrase: staged?.stagedRememberKeyPassphrase,
      );
      if (!mounted) return;
      if (route != null && !route.isCurrent) {
        setState(() => _isSaving = false);
        return;
      }
      if (saveResult.authStoreBlocked && widget.onResetToMachines != null) {
        widget.onResetToMachines!();
        return;
      }
      if (!widget.isEditing &&
          saveResult.saved.autoConnect &&
          !saveResult.knownHostsBlocked &&
          !saveResult.authStoreBlocked &&
          !widget.controller.areAllConnectionsBlockedByKnownHosts &&
          !widget.controller.machineLoad.isBlocked &&
          widget.onOpenFeedForHost != null) {
        widget.onOpenFeedForHost!(saveResult.saved.id);
        return;
      }
      if (route == null || route.isCurrent) {
        Navigator.of(context).pop(false);
      } else {
        Navigator.of(context).removeRoute(route);
      }
    } on StorageCorruptException catch (e) {
      unawaited(widget.controller.reloadStores(connectAuto: false));
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveErrorMessage = e.message;
      });
      _scrollToKey(_saveBannerKey);
    } on StorageUnavailableException catch (e) {
      unawaited(widget.controller.reloadStores(connectAuto: false));
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveErrorMessage = e.message;
      });
      _scrollToKey(_saveBannerKey);
    } on KnownHostStoreCorruptException catch (e) {
      unawaited(widget.controller.refreshKnownHostsOnly());
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveErrorMessage = e.message;
      });
      _scrollToKey(_saveBannerKey);
    } on KnownHostStoreUnavailableException catch (e) {
      unawaited(widget.controller.refreshKnownHostsOnly());
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveErrorMessage = e.message;
      });
      _scrollToKey(_saveBannerKey);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveErrorMessage =
            'Failed to save host. Check the SSH key and secure storage.';
      });
      _scrollToKey(_saveBannerKey);
    }
  }

  Future<void> _onForgetHostKey(String hostPortKey) async {
    if (_isBusy) return;
    setState(() {
      _isMutatingPin = true;
      _saveErrorMessage = null;
    });
    try {
      final sharingAll = widget.controller.profilesSharingHostPortKey(
        hostPortKey,
      );
      final sharingOthers = widget.controller.profilesSharingHostPortKey(
        hostPortKey,
        excludeMachineId: widget.existingProfile?.id,
      );
      final confirmed = await showForgetKeyConfirmModal(
        context: context,
        hostPortKey: hostPortKey,
        affectedProfiles: sharingOthers.isNotEmpty ? sharingAll : const [],
      );
      if (!confirmed || !mounted) return;
      await widget.controller.forgetHostKey(hostPortKey);
    } catch (e) {
      unawaited(widget.controller.refreshKnownHostsOnly());
      if (!mounted) return;
      setState(() {
        _saveErrorMessage = 'Failed to forget host key: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isMutatingPin = false);
      }
    }
  }

  Future<void> _onDeleteMachine() async {
    final existing = widget.existingProfile;
    if (existing == null || _isBusy) return;

    final route = ModalRoute.of(context);
    final otherProfiles = widget.controller.profilesSharingHostPortKey(
      existing.hostPortKey,
      excludeMachineId: existing.id,
    );
    final pinNote = otherProfiles.isEmpty
        ? 'This disconnects any active session and removes the saved profile. Its pinned TOFU host key will also be removed because no other machine uses ${existing.hostPortKey}.'
        : 'This disconnects any active session and removes the saved profile. The pinned TOFU host key for ${existing.hostPortKey} will be kept because ${otherProfiles.map((m) => m.name).join(', ')} still uses it.';

    setState(() {
      _isSaving = true;
      _saveErrorMessage = null;
    });
    try {
      final confirmed = await showHerdrConfirmModal(
        context: context,
        title: 'Delete "${existing.name}"?',
        message: pinNote,
        confirmLabel: 'Delete',
      );
      if (!confirmed || !mounted) {
        if (mounted) setState(() => _isSaving = false);
        return;
      }

      await widget.controller.deleteMachine(existing.id);
      if (!mounted) return;
      if (widget.controller.machines.isEmpty &&
          widget.onResetToMachines != null) {
        widget.onResetToMachines!();
        return;
      }
      if (route == null || route.isCurrent) {
        Navigator.of(context).pop(true);
      } else {
        Navigator.of(context).removeRoute(route);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveErrorMessage = 'Failed to delete machine: $e';
      });
    }
  }

  void _selectAuthMode(int index) {
    final mode = AuthMode.values[index];
    if (mode == _authMode) return;
    _authMode = mode;
    _passwordController.clear();
    _changingPassword = false;
    _portError = _passwordError = _keyError = null;
    _updateHostWarningHint(_hostController.text);
    _onConnectionSettingsChanged(endpointOrSecretEdited: true);
  }

  Future<void> _pickKey() async {
    final keyId = await HerdrModalDialog.show<String>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final load = widget.controller.keyLoad;
          return HerdrModalDialog(
            title: 'SELECT SSH KEY',
            actions: [
              HerdrSecondaryButton(
                label: 'CANCEL',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
            child: switch (load.status) {
              AuthStoreStatus.locked => const Text(
                'Keychain / Keystore is locked.',
              ),
              AuthStoreStatus.corrupt => const Text('Key Vault is corrupted.'),
              _ when load.keys.isEmpty => const Text('No saved SSH keys.'),
              _ => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final key in load.keys)
                    HerdrSelectField(
                      label: key.name,
                      value: key.fingerprintSha256,
                      statusLabel: key.id == _keyId ? 'SELECTED' : null,
                      onPressed: () => Navigator.of(context).pop(key.id),
                    ),
                ],
              ),
            },
          );
        },
      ),
    );
    if (!mounted || keyId == null || keyId == _keyId) return;
    _keyId = keyId;
    _keyError = null;
    _onConnectionSettingsChanged(endpointOrSecretEdited: true);
  }

  Widget _buildKeyFields() {
    final key = widget.controller.keyLoad.keys
        .where((key) => key.id == _keyId)
        .firstOrNull;
    return Column(
      key: _keyFieldKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HerdrSelectField(
          label: 'SSH Key',
          labelAction: HerdrSecondaryButton(
            label: 'MANAGE KEYS →',
            onPressed: _isSaving
                ? null
                : () => Navigator.of(context).pushNamed('/keys'),
          ),
          value: key == null
              ? (_keyId == null
                    ? 'Select a saved key'
                    : 'Selected key unavailable')
              : '${key.name} · ${key.fingerprintSha256}',
          statusLabel: key == null ? null : 'SAVED',
          statusTone: HerdrTone.ok,
          onPressed: _isSaving ? null : _pickKey,
        ),
        if (_keyError case final error?)
          Text(error, style: TextStyle(color: context.herdrTheme.danger)),
      ],
    );
  }

  void _editStoredPassword({bool clear = false}) {
    _passwordController.clear();
    _passwordError = null;
    _changingPassword = clear ? false : !_changingPassword;
    if (clear) {
      _pendingClearPassword = true;
      _rememberPassword = false;
    }
    _onConnectionSettingsChanged(endpointOrSecretEdited: true);
  }

  Widget _buildPasswordFields() {
    final hasPasswordToReplace =
        _testResult?.stagedPassword != null || _overridePassword != null;
    final String passwordStatus;
    if (_effectivePendingClear) {
      passwordStatus = 'Cleared — prompts on connect';
    } else if (!_rememberPassword ||
        (_connectionEndpointChanged && !hasPasswordToReplace)) {
      passwordStatus = 'Will be cleared on Save — prompts on connect';
    } else if (hasPasswordToReplace) {
      passwordStatus = 'Will be replaced on Save';
    } else if (_passwordQuarantined) {
      passwordStatus = 'Saved password corrupted/quarantined';
    } else {
      passwordStatus = 'Saved in Keychain/Keystore';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_hasStoredPassword) ...[
          HerdrReadOnlyBadge(fieldLabel: 'SSH Password', label: passwordStatus),
          const SizedBox(height: HerdrSpacing.space8),
          Wrap(
            spacing: HerdrSpacing.space8,
            runSpacing: HerdrSpacing.space8,
            children: [
              HerdrSecondaryButton(
                label: _changingPassword ? 'CANCEL CHANGE' : 'CHANGE PASSWORD',
                onPressed: _isSaving ? null : () => _editStoredPassword(),
              ),
              HerdrDangerOutlineButton(
                label: 'CLEAR',
                onPressed: _isSaving
                    ? null
                    : () => _editStoredPassword(clear: true),
              ),
            ],
          ),
          const SizedBox(height: HerdrSpacing.space8),
        ],
        if (!_hasStoredPassword || _changingPassword) ...[
          HerdrTextField(
            key: _passwordFieldKey,
            label: 'SSH Password',
            controller: _passwordController,
            allowVisibilityToggle: true,
            enabled: !_isSaving,
            errorText: _passwordError,
            onChanged: (_) {
              _passwordError = null;
              _onConnectionSettingsChanged(endpointOrSecretEdited: true);
            },
          ),
          const SizedBox(height: HerdrSpacing.space8),
        ],
        HerdrSwitch(
          title: 'Remember password in Keychain/Keystore',
          subtitle: _rememberPassword ? null : 'Ask for the password when needed and keep it in memory for this app session.',
          value: _rememberPassword,
          onChanged: _isSaving
              ? null
              : (value) => setState(() => _rememberPassword = value),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final existing = widget.existingProfile;
    final isNewTailscaleHost =
        !widget.isEditing && _authMode == AuthMode.tailscaleSsh;
    const tailscaleMethod = HerdrReadOnlyBadge(
      fieldLabel: 'Auth Method',
      label: 'Tailscale SSH (Keyless)',
      badgeText: 'KEYLESS',
    );
    final usernameField = HerdrTextField(
      key: _usernameFieldKey,
      label: 'SSH Username',
      controller: _usernameController,
      hintText: 'alexis',
      errorText: _usernameError,
      onChanged: (_) {
        _usernameError = null;
        _onConnectionSettingsChanged(endpointOrSecretEdited: true);
      },
    );
    final pin = existing != null
        ? widget.controller.pinForHostPortKey(existing.hostPortKey)
        : null;
    final isPinQuarantined =
        existing != null &&
        widget.controller.isHostPortKeyQuarantined(existing.hostPortKey);

    final viewportSize = MediaQuery.sizeOf(context);
    final isLandscape = viewportSize.width >= 600 && viewportSize.height < 500;

    return PopScope(
      canPop: !_isSaving,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && _isTesting) {
          _releaseProbe()?.cancel();
        }
      },
      child: HerdrScaffold(
        appBar: HerdrTopBar(
          compact: isLandscape,
          leading: [
            HerdrTopBarCellButton(
              label: '‹ HOSTS',
              semanticLabel: 'Back',
              compact: isLandscape,
              onPressed: () {
                if (_isTesting) {
                  _releaseProbe()?.cancel();
                }
                Navigator.of(context).maybePop();
              },
            ),
          ],
          middle: Align(
            alignment: Alignment.centerLeft,
            child: HerdrTopBarCellButton(
              label: existing == null ? 'NEW HOST' : 'EDIT: ${existing.name}',
              active: true,
              compact: isLandscape,
            ),
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            HerdrSpacing.space12,
            HerdrSpacing.space12,
            HerdrSpacing.space12,
            HerdrSpacing.space20,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_saveErrorMessage != null) ...[
                HerdrBanner(
                  key: _saveBannerKey,
                  tone: HerdrTone.danger,
                  title: 'Unable to save host',
                  message: _saveErrorMessage,
                ),
                const SizedBox(height: HerdrSpacing.space12),
              ],
              if (_testResult != null) ...[
                _buildTestSuccessBanner(context, _testResult!),
                const SizedBox(height: HerdrSpacing.space12),
              ],
              if (_testError != null) ...[
                _buildTestErrorBanner(context, _testError!),
                const SizedBox(height: HerdrSpacing.space12),
              ],
              Text(
                'Auth Mode',
                style: tokens.monoBody.copyWith(color: tokens.muted),
              ),
              const SizedBox(height: HerdrSpacing.space6),
              HerdrSegmentedControl(
                labels: const ['TAILSCALE', 'PASSWORD', 'KEY'],
                selectedIndex: _authMode.index,
                onChanged: _isSaving ? null : _selectAuthMode,
              ),
              const SizedBox(height: HerdrSpacing.space12),
              HerdrTextField(
                key: _nameFieldKey,
                label: 'Display Name',
                controller: _nameController,
                hintText: 'Mac Studio',
                errorText: _nameError,
                onChanged: (_) {
                  if (_nameError != null) {
                    setState(() => _nameError = null);
                  }
                },
              ),
              const SizedBox(height: HerdrSpacing.space12),
              HerdrTextField(
                key: _hostFieldKey,
                label: _authMode == AuthMode.tailscaleSsh
                    ? 'Tailscale Host (MagicDNS or 100.x.y.z)'
                    : 'Host / IP',
                controller: _hostController,
                hintText: 'mac-studio.tail91a.ts.net',
                errorText: _hostError,
                keyboardType: TextInputType.url,
                onChanged: _onHostChanged,
              ),
              if (_hostWarningHint != null && _hostError == null) ...[
                const SizedBox(height: HerdrSpacing.space8),
                HerdrBanner(
                  tone: HerdrTone.warn,
                  title: 'NON-TAILSCALE IP DETECTED',
                  message: _hostWarningHint,
                ),
              ],
              const SizedBox(height: HerdrSpacing.space12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: _authMode == AuthMode.tailscaleSsh
                        ? const HerdrReadOnlyBadge(
                            fieldLabel: 'Port',
                            label: '22',
                            badgeText: 'FIXED 22',
                          )
                        : HerdrTextField(
                            key: _portFieldKey,
                            label: 'Port',
                            controller: _portController,
                            keyboardType: TextInputType.number,
                            errorText: _portError,
                            onChanged: (_) {
                              _portError = null;
                              _onConnectionSettingsChanged(
                                endpointOrSecretEdited: true,
                              );
                            },
                          ),
                  ),
                  const SizedBox(width: HerdrSpacing.space10),
                  Expanded(
                    flex: 3,
                    child: isNewTailscaleHost ? tailscaleMethod : usernameField,
                  ),
                ],
              ),
              const SizedBox(height: HerdrSpacing.space12),
              switch (_authMode) {
                AuthMode.tailscaleSsh =>
                  isNewTailscaleHost ? usernameField : tailscaleMethod,
                AuthMode.password => _buildPasswordFields(),
                AuthMode.privateKey => _buildKeyFields(),
              },
              const SizedBox(height: HerdrSpacing.space12),
              HerdrTextField(
                key: _sessionFieldKey,
                label: 'Herdr Session Name (optional)',
                controller: _sessionNameController,
                hintText: 'default (~/.config/herdr/herdr.sock)',
                errorText: _sessionNameError,
                onChanged: (_) {
                  if (_sessionNameError != null) {
                    setState(() => _sessionNameError = null);
                  }
                  _onConnectionSettingsChanged();
                },
              ),
              const SizedBox(height: HerdrSpacing.space12),
              HerdrCollapsibleSection(
                key: ValueKey<String>('advanced-$_advancedSectionEpoch'),
                title: 'Custom Socket Path (Advanced)',
                initiallyExpanded: _advancedExpanded,
                onExpansionChanged: (expanded) {
                  _advancedExpanded = expanded;
                },
                child: HerdrTextField(
                  key: _socketFieldKey,
                  label: 'Custom Socket Path (optional override)',
                  controller: _customSocketController,
                  hintText: '/run/user/1000/herdr.sock',
                  errorText: _customSocketError,
                  onChanged: (_) {
                    if (_customSocketError != null) {
                      setState(() => _customSocketError = null);
                    }
                    _onConnectionSettingsChanged();
                  },
                ),
              ),
              const SizedBox(height: HerdrSpacing.space12),
              HerdrSwitch(
                title: 'Auto-connect on launch',
                subtitle: 'Connect automatically when app opens or resumes',
                value: _autoConnect,
                onChanged: (value) {
                  setState(() => _autoConnect = value);
                },
              ),
              if (existing != null && (pin != null || isPinQuarantined)) ...[
                const SizedBox(height: HerdrSpacing.space12),
                HerdrCard(
                  variant: HerdrCardVariant.muted,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Pinned Host Key',
                              style: TextStyle(
                                color: tokens.fg,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          HerdrStatusPill(
                            tone: isPinQuarantined
                                ? HerdrTone.danger
                                : HerdrTone.ok,
                            label: isPinQuarantined ? 'Corrupt Pin' : 'Trusted',
                          ),
                        ],
                      ),
                      const SizedBox(height: HerdrSpacing.space8),
                      Text(
                        isPinQuarantined
                            ? 'Corrupt pin quarantined for ${existing.hostPortKey}.'
                            : '${pin!.keyType} • ${pin.fingerprintSha256}',
                        style: tokens.monoBody.copyWith(color: tokens.muted),
                      ),
                      const SizedBox(height: HerdrSpacing.space10),
                      HerdrSecondaryButton(
                        label: 'Forget Host Key',
                        compact: true,
                        expanded: true,
                        onPressed: _isBusy
                            ? null
                            : () => _onForgetHostKey(existing.hostPortKey),
                      ),
                    ],
                  ),
                ),
              ],
              if (widget.controller.areAllConnectionsBlockedByKnownHosts) ...[
                const SizedBox(height: HerdrSpacing.space12),
                const HerdrBanner(
                  tone: HerdrTone.warn,
                  title: 'Test Connection paused (known_hosts unavailable)',
                  message: 'Resolve the known_hosts storage banner on the Hosts screen before testing connections.',
                ),
              ],
              const SizedBox(height: HerdrSpacing.space14),
              if (_isTesting) ...[
                HerdrCard(
                  variant: HerdrCardVariant.muted,
                  child: Row(
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(width: HerdrSpacing.space12),
                      Expanded(
                        child: Text(
                          'Testing SSH, Protocol 22 ping, and event stream…',
                          style: TextStyle(color: tokens.muted, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: HerdrSpacing.space10),
                Row(
                  children: [
                    const Expanded(
                      child: HerdrSecondaryButton(
                        label: 'TEST CONNECTION',
                        expanded: true,
                        onPressed: null,
                      ),
                    ),
                    const SizedBox(width: HerdrSpacing.space8),
                    Expanded(
                      child: HerdrSecondaryButton(
                        label: 'CANCEL TEST',
                        expanded: true,
                        onPressed: _onCancelTest,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: HerdrSpacing.space8),
                HerdrPrimaryButton(
                  label: (!widget.isEditing && _autoConnect)
                      ? 'SAVE & CONNECT'
                      : 'SAVE',
                  expanded: true,
                  onPressed: null,
                ),
              ] else if (_testResult != null) ...[
                HerdrPrimaryButton(
                  label: (!widget.isEditing && _autoConnect)
                      ? 'SAVE & CONNECT'
                      : 'SAVE',
                  expanded: true,
                  onPressed: _isBusy ? null : _onSave,
                ),
              ] else ...[
                Row(
                  children: [
                    Expanded(
                      child: HerdrSecondaryButton(
                        label: _testError == null
                            ? 'TEST CONNECTION'
                            : 'RETRY TEST',
                        expanded: true,
                        onPressed: _isBusy || _isTestBlocked
                            ? null
                            : _onTestConnection,
                      ),
                    ),
                    const SizedBox(width: HerdrSpacing.space8),
                    Expanded(
                      child: HerdrPrimaryButton(
                        label: (!widget.isEditing && _autoConnect)
                            ? 'SAVE & CONNECT'
                            : 'SAVE',
                        expanded: true,
                        onPressed: _isBusy ? null : _onSave,
                      ),
                    ),
                  ],
                ),
              ],
              if (widget.isEditing) ...[
                const SizedBox(height: HerdrSpacing.space10),
                HerdrDangerOutlineButton(
                  label: 'Delete Machine',
                  expanded: true,
                  onPressed: _isBusy ? null : _onDeleteMachine,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTestSuccessBanner(
    BuildContext context,
    TestConnectionResult result,
  ) {
    final pinNote = switch (result.pinStatus) {
      TestConnectionPinStatus.matched => 'matched pinned key',
      TestConnectionPinStatus.stagedFirstUse => 'staged until Save',
      TestConnectionPinStatus.stagedReplacement =>
        'replacement staged until Save',
    };

    return HerdrBanner(
      tone: HerdrTone.ok,
      title: 'Connection verified (RPC + Events)',
      body: HerdrKeyValueList(
        rows: [
          HerdrKeyValueRow(
            label: 'Herdr',
            value:
                '${result.serverVersion} (Protocol ${result.protocolVersion})',
          ),
          const HerdrKeyValueRow(
            label: 'Events',
            value: 'subscription_started (24 kinds)',
          ),
          HerdrKeyValueRow(
            label: 'Auth Mode',
            value: formatMachineAuthMode(_authMode),
          ),
          HerdrKeyValueRow(
            label: 'Host key',
            value: '${result.fingerprintSha256} ($pinNote)',
            monospaceValue: true,
          ),
          HerdrKeyValueRow(
            label: 'Bridge',
            value:
                '${result.bridgeTool.wireValue} -> ${result.resolvedSocketPath}',
            monospaceValue: true,
          ),
          HerdrKeyValueRow(
            label: 'Latency',
            value: '${result.pingRtt.inMilliseconds} ms',
          ),
        ],
      ),
    );
  }

  Widget _buildTestErrorBanner(
    BuildContext context,
    HerdrTransportError error,
  ) {
    final tokens = context.herdrTheme;
    final hints = troubleshootingHintsForError(error, authMode: _authMode);

    return HerdrBanner(
      tone: HerdrTone.danger,
      title: formatTransportErrorTitle(error, authMode: _authMode),
      message:
          '${redactAuthCheckUrls(error.message)} Staged TOFU trust cleared.',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final hint in hints)
            Padding(
              padding: const EdgeInsets.only(top: HerdrSpacing.space4),
              child: Text(
                '• $hint',
                style: TextStyle(color: tokens.muted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}
