/// Add / Edit Machine screen (`/machines/new`, `/machines/:id/edit`)
/// per `SSH.md` §5, §6, and §7.2.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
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
    this.onOpenFeedForHost,
    this.onResetToMachines,
  });

  final MachineShellController controller;
  final MachineProfile? existingProfile;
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
  late final TextEditingController _sessionNameController;
  late final TextEditingController _customSocketController;
  late bool _autoConnect;

  late bool _advancedExpanded;
  int _advancedSectionEpoch = 0;

  final GlobalKey _saveBannerKey = GlobalKey();
  final GlobalKey _nameFieldKey = GlobalKey();
  final GlobalKey _hostFieldKey = GlobalKey();
  final GlobalKey _usernameFieldKey = GlobalKey();
  final GlobalKey _sessionFieldKey = GlobalKey();
  final GlobalKey _socketFieldKey = GlobalKey();

  String? _nameError;
  String? _hostError;
  String? _usernameError;
  String? _sessionNameError;
  String? _customSocketError;
  String? _hostWarningHint;

  TestConnectionHandle? _activeProbe;
  String? _probeTargetSettingsKey;
  String? _testedSettingsKey;
  StreamSubscription<HostKeyChallenge>? _probeTofuSub;
  StreamSubscription<AuthCheckRequired>? _probeAuthSub;
  StreamSubscription<TestConnectionSubStageChanged>? _probeSubStageSub;
  bool _probeModalOpen = false;
  bool _probeCancelledByUser = false;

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
    _abortInFlightProbe(markUserCancelled: true);
    _nameController.dispose();
    _hostController.dispose();
    _usernameController.dispose();
    _sessionNameController.dispose();
    _customSocketController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _updateHostWarningHint(String rawHost) {
    if (_authMode != AuthMode.tailscaleSsh) return;
    try {
      final normalized = parseAndValidateHost(rawHost);
      _hostWarningHint = normalized.warningHint;
    } on ModelValidationException {
      _hostWarningHint = null;
    }
  }

  AuthMode get _authMode =>
      widget.existingProfile?.authMode ?? AuthMode.tailscaleSsh;
  int get _port => widget.existingProfile?.port ?? 22;
  bool get _isTestBlocked {
    final controller = widget.controller;
    final profile = widget.existingProfile;
    return profile != null
        ? controller.isConnectionBlocked(profile)
        : controller.areAllConnectionsBlockedByKnownHosts ||
              controller.machineLoad.isBlocked;
  }

  static String _settingsKeyForProfile(MachineProfile p) =>
      '${p.hostPortKey}\n${p.username}\n${p.sessionName ?? ''}\n${p.customSocketPath ?? ''}';

  String? _currentSettingsKey() {
    try {
      final host = parseAndValidateHost(_hostController.text)
          .formatHostPortKey(_port);
      final username = validateUsername(_usernameController.text);
      final session = validateSessionName(_sessionNameController.text) ?? '';
      final socket =
          validateCustomSocketPath(_customSocketController.text) ?? '';
      return '$host\n$username\n$session\n$socket';
    } on ModelValidationException {
      return null;
    }
  }

  void _onConnectionSettingsChanged({bool clearHostHint = false}) {
    final nextSettingsKey = _currentSettingsKey();

    if (_isTesting && nextSettingsKey != _probeTargetSettingsKey) {
      // §7.2: abort in-flight probe if target connection settings change mid-test.
      _abortInFlightProbe(markUserCancelled: true);
    }

    setState(() {
      if (clearHostHint) {
        _hostError = null;
        _updateHostWarningHint(_hostController.text);
      }
      _saveErrorMessage = null;
      if (_testResult != null && nextSettingsKey != _testedSettingsKey) {
        // §7.2: changing connection settings immediately discards staged result.
        _testResult = null;
        _testedSettingsKey = null;
      }
      if (!_isTesting && _probeTargetSettingsKey != null) {
        _probeTargetSettingsKey = null;
      }
    });
  }

  void _onHostChanged(String value) {
    _onConnectionSettingsChanged(clearHostHint: true);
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
        usernameErr != null ||
        sessionErr != null ||
        socketErr != null ||
        validName == null ||
        validHost == null ||
        validUsername == null) {
      final firstInvalidKey = nameErr != null
          ? _nameFieldKey
          : hostErr != null
          ? _hostFieldKey
          : usernameErr != null
          ? _usernameFieldKey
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
      port: _port,
      username: validUsername,
      authMode: _authMode,
      keyId: widget.existingProfile?.keyId,
      rememberPassword: widget.existingProfile?.rememberPassword ?? true,
      sessionName: validSessionName,
      customSocketPath: validSocketPath,
      autoConnect: _autoConnect,
      createdAt: widget.existingProfile?.createdAt ?? widget.controller.now(),
      lastConnectedAt: widget.existingProfile?.lastConnectedAt,
    );
  }

  void _abortInFlightProbe({required bool markUserCancelled}) {
    final probe = _activeProbe;
    if (probe != null) {
      if (markUserCancelled) {
        _probeCancelledByUser = true;
      }
      probe.cancel();
    }
    _activeProbe = null;
    _probeTargetSettingsKey = null;
    unawaited(_probeTofuSub?.cancel());
    _probeTofuSub = null;
    unawaited(_probeAuthSub?.cancel());
    _probeAuthSub = null;
    unawaited(_probeSubStageSub?.cancel());
    _probeSubStageSub = null;
    _probeModalOpen = false;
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
        probeFuture: handle.future,
        onCancelProbe: () {
          _abortInFlightProbe(markUserCancelled: true);
          if (mounted) {
            setState(() {
              _testResult = null;
              _testError = null;
            });
          }
        },
      ).whenComplete(() {
        _probeModalOpen = false;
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

    final handle = widget.controller.startTestConnection(candidate);
    final targetSettingsKey = _settingsKeyForProfile(candidate);
    setState(() {
      _activeProbe = handle;
      _probeTargetSettingsKey = targetSettingsKey;
      _probeCancelledByUser = false;
      _probeModalOpen = false;
      _testResult = null;
      _testedSettingsKey = null;
      _testError = null;
      _saveErrorMessage = null;
    });

    final bridge = ProbeModalBridge();

    _probeTofuSub = widget.controller.transportPool.hostKeyChallenges.listen((
      challenge,
    ) {
      if (!mounted ||
          _activeProbe?.probeId != handle.probeId ||
          challenge.correlationId != handle.probeId ||
          challenge.handshakeId != handle.handshakeId) {
        return;
      }
      bridge.update(ProbeModalSnapshot(tofu: challenge));
      _openUnifiedProbeModal(
        candidate: candidate,
        handle: handle,
        bridge: bridge,
      );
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
      bridge.update(ProbeModalSnapshot(auth: authChallenge));
      _openUnifiedProbeModal(
        candidate: candidate,
        handle: handle,
        bridge: bridge,
      );
    });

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
      unawaited(_probeTofuSub?.cancel());
      unawaited(_probeAuthSub?.cancel());
      unawaited(_probeSubStageSub?.cancel());
      _probeTofuSub = null;
      _probeAuthSub = null;
      _probeSubStageSub = null;
      setState(() {
        _activeProbe = null;
        _probeTargetSettingsKey = null;
        _testResult = result;
        _testedSettingsKey = targetSettingsKey;
        _testError = null;
      });
    } on HerdrTransportError catch (e) {
      if (!mounted || _activeProbe?.probeId != handle.probeId) return;
      unawaited(_probeTofuSub?.cancel());
      unawaited(_probeAuthSub?.cancel());
      unawaited(_probeSubStageSub?.cancel());
      _probeTofuSub = null;
      _probeAuthSub = null;
      _probeSubStageSub = null;
      setState(() {
        _activeProbe = null;
        _probeTargetSettingsKey = null;
        _testResult = null;
        _testedSettingsKey = null;
        _testError = _probeCancelledByUser ? null : e;
      });
      if (e.kind == HerdrTransportErrorKind.knownHostStoreCorrupt ||
          e.kind == HerdrTransportErrorKind.storageUnavailable) {
        unawaited(widget.controller.refreshKnownHostsOnly());
      }
    } catch (e) {
      if (!mounted || _activeProbe?.probeId != handle.probeId) return;
      unawaited(_probeTofuSub?.cancel());
      unawaited(_probeAuthSub?.cancel());
      unawaited(_probeSubStageSub?.cancel());
      _probeTofuSub = null;
      _probeAuthSub = null;
      _probeSubStageSub = null;
      setState(() {
        _activeProbe = null;
        _probeTargetSettingsKey = null;
        _testResult = null;
        _testedSettingsKey = null;
        _testError = _probeCancelledByUser
            ? null
            : HerdrTransportError(
                kind: HerdrTransportErrorKind.sshError,
                message: 'Connection test failed: $e',
                isRetryable: true,
              );
      });
    }
  }

  void _onCancelTest() {
    if (!_isTesting) return;
    _abortInFlightProbe(markUserCancelled: true);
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
      );
      if (!mounted) return;
      if (route != null && !route.isCurrent) {
        setState(() => _isSaving = false);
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
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _saveErrorMessage = 'Failed to save host: $e';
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

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final existing = widget.existingProfile;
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
          _abortInFlightProbe(markUserCancelled: true);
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
                  _abortInFlightProbe(markUserCancelled: true);
                }
                Navigator.of(context).maybePop();
              },
            ),
          ],
          middle: Align(
            alignment: Alignment.centerLeft,
            child: HerdrTopBarCellButton(
              label: widget.isEditing ? 'EDIT HOST' : 'NEW HOST',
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
                label: 'Tailscale Host (MagicDNS or 100.x.y.z)',
                controller: _hostController,
                hintText: 'mac-studio.tail91a.ts.net',
                errorText: _hostError,
                keyboardType: TextInputType.url,
                onChanged: _onHostChanged,
              ),
              if (_hostWarningHint != null && _hostError == null) ...[
                const SizedBox(height: HerdrSpacing.space6),
                Text(
                  _hostWarningHint!,
                  style: TextStyle(
                    color: tokens.warn,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              const SizedBox(height: HerdrSpacing.space12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: HerdrTextField(
                      key: _usernameFieldKey,
                      label: 'SSH Username',
                      controller: _usernameController,
                      hintText: 'alexis',
                      errorText: _usernameError,
                      onChanged: (_) {
                        if (_usernameError != null) {
                          setState(() => _usernameError = null);
                        }
                        _onConnectionSettingsChanged();
                      },
                    ),
                  ),
                  const SizedBox(width: HerdrSpacing.space10),
                  Expanded(
                    flex: 1,
                    child: HerdrTextField(
                      label: 'Port (locked)',
                      initialValue: '$_port',
                      readOnly: true,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: HerdrSpacing.space12),
              HerdrReadOnlyBadge(
                fieldLabel: 'Auth Mode',
                label: switch (_authMode) {
                  AuthMode.tailscaleSsh => 'Tailscale SSH (Keyless)',
                  AuthMode.password => 'SSH password',
                  AuthMode.privateKey => 'SSH private key',
                },
                badgeText: 'V1',
              ),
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
                        label: 'TEST CONNECTION',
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
    final hints = troubleshootingHintsForError(error);

    return HerdrBanner(
      tone: HerdrTone.danger,
      title: formatTransportErrorTitle(error),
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
