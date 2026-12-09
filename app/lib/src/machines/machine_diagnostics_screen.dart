/// Reactive Host Details screen (`/machines/:id/diagnostics`) per `SSH.md`
/// §7.4 and `NAV.md` §4.0.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'machine_form_screen.dart';
import 'machine_formatting.dart';
import 'machine_shell_controller.dart';
import 'security_modals.dart';

/// Displays live transport, protocol, pin, and error details for a machine.
class MachineDiagnosticsScreen extends StatefulWidget {
  const MachineDiagnosticsScreen({
    super.key,
    required this.controller,
    required this.machineId,
    this.onOpenFeedForHost,
    this.onResetToMachines,
  });

  final MachineShellController controller;
  final String machineId;
  final FutureOr<void> Function(MachineProfile machine)? onOpenFeedForHost;
  final VoidCallback? onResetToMachines;

  @override
  State<MachineDiagnosticsScreen> createState() =>
      _MachineDiagnosticsScreenState();
}

class _MachineDiagnosticsScreenState extends State<MachineDiagnosticsScreen> {
  bool _isPinging = false;
  int _pingSeq = 0;
  Duration? _lastPingRttOverride;
  String? _pingErrorMessage;
  String? _actionErrorMessage;
  bool _modalOpen = false;
  bool _allowAutoSecurityModal = false;
  int? _lastPromptedHandshakeId;
  Timer? _countdownTimer;
  StreamSubscription<MachineTransportState>? _transportStateSub;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _transportStateSub = widget.controller.transportPool.stateChanges.listen((
      state,
    ) {
      if (!mounted || state.machineId != widget.machineId) return;
      if (_isSettledOrFailedState(state)) {
        _allowAutoSecurityModal = false;
      }
    });
    _syncCountdownTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (_allowAutoSecurityModal && (route == null || route.isCurrent)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final machine = widget.controller.machineById(widget.machineId);
        if (machine == null) return;
        _maybeOpenFocusedModal(
          machine,
          widget.controller.stateFor(widget.machineId),
        );
      });
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    unawaited(_transportStateSub?.cancel());
    _transportStateSub = null;
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  bool _isSettledOrFailedState(MachineTransportState state) =>
      state.phase == ConnectionPhase.connected ||
      (state.phase == ConnectionPhase.disconnected &&
          state.intent != ConnectionIntent.manualActive) ||
      state.phase == ConnectionPhase.error ||
      state.phase == ConnectionPhase.reconnecting;

  void _syncCountdownTimer() {
    final state = widget.controller.stateFor(widget.machineId);
    final needsTicker =
        state.phase == ConnectionPhase.reconnecting &&
        state.nextRetryAt != null;
    if (needsTicker && _countdownTimer == null) {
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {});
      });
    } else if (!needsTicker && _countdownTimer != null) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    final isCurrent = route == null || route.isCurrent;
    final machine = widget.controller.machineById(widget.machineId);
    if (machine == null) {
      _allowAutoSecurityModal = false;
      // Only auto-pop when Host Details is current AND storage confirmed
      // removal (not when Edit owns its pop or store read is transiently blocked).
      if (isCurrent && !widget.controller.machineLoad.isBlocked) {
        Navigator.of(context).maybePop();
      } else {
        setState(() {});
      }
      return;
    }

    final state = widget.controller.stateFor(widget.machineId);
    if (state.phase != ConnectionPhase.connected) {
      _lastPingRttOverride = null;
      _pingErrorMessage = null;
      _isPinging = false;
    }
    _syncCountdownTimer();
    setState(() {});
    _maybeOpenFocusedModal(machine, state);
  }

  void _maybeOpenFocusedModal(
    MachineProfile machine,
    MachineTransportState state,
  ) {
    if (_modalOpen || !_allowAutoSecurityModal) return;
    if (widget.controller.focusedMachineId != machine.id) return;

    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;

    if (state.phase == ConnectionPhase.awaitingCredential &&
        widget.controller.isConnectionBlocked(machine)) {
      return;
    }
    final handshakeId = interactiveSecurityHandshakeId(state);
    if (handshakeId == null || _lastPromptedHandshakeId == handshakeId) return;
    _lastPromptedHandshakeId = handshakeId;
    unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
  }

  void _connectFromDetails(MachineProfile machine) {
    if (widget.controller.isConnectionBlocked(machine) ||
        !widget.controller.transportPool.isActive) {
      return;
    }
    _allowAutoSecurityModal = true;
    widget.controller.connectInteractive(machine);
  }

  void _retryFromDetails(
    MachineProfile machine, {
    bool bypassStoredPassphrase = false,
  }) {
    if (widget.controller.isConnectionBlocked(machine) ||
        !widget.controller.transportPool.isActive) {
      return;
    }
    _allowAutoSecurityModal = true;
    widget.controller.retryInteractive(
      machine,
      bypassStoredPassphrase: bypassStoredPassphrase,
    );
  }

  SshKeyEntry? _selectedKey(MachineProfile machine) => widget
      .controller
      .keyLoad
      .keys
      .where((key) => key.id == machine.keyId)
      .firstOrNull;

  String _authModeLabel(MachineProfile machine) => formatMachineAuthMode(
    machine.authMode,
    keyName: _selectedKey(machine)?.name,
  );

  Future<void> _openSecurityModal(
    MachineProfile machine, {
    required bool openedFromMismatchError,
  }) async {
    if (_modalOpen || !mounted) return;
    _modalOpen = true;
    final openingHandshakeId = interactiveSecurityHandshakeId(
      widget.controller.stateFor(machine.id),
    );
    try {
      await showMachineSecurityModal(
        context: context,
        controller: widget.controller,
        machine: machine,
        openedFromMismatchError: openedFromMismatchError,
      );
    } finally {
      _modalOpen = false;
      _lastPromptedHandshakeId = null;
      final afterState = widget.controller.stateFor(machine.id);
      if (_isSettledOrFailedState(afterState) ||
          interactiveSecurityHandshakeId(afterState) == openingHandshakeId) {
        _allowAutoSecurityModal = false;
      }
    }
  }

  Future<void> _pingNow(MachineProfile machine) async {
    if (_isPinging) return;
    setState(() {
      _isPinging = true;
      _pingErrorMessage = null;
    });
    final sw = Stopwatch()..start();
    try {
      final response = await widget.controller.transportPool.sendRpc(
        machine.id,
        HerdrRequest.ping(id: 'diag-ping-${++_pingSeq}'),
        suppressCoupledRecoveryOnStalledOpen: true,
      );
      sw.stop();
      final pong = PingResult.fromJson(response.result);
      if (!pong.isSupportedProtocol) {
        throw HerdrTransportError(
          kind: HerdrTransportErrorKind.protocolMismatch,
          message: 'Expected Herdr Protocol 22, got ${pong.protocol}.',
          isRetryable: false,
        );
      }
      if (!mounted) return;
      setState(() {
        _isPinging = false;
        _lastPingRttOverride = sw.elapsed;
        _pingErrorMessage = null;
      });
    } on HerdrTransportError catch (e) {
      if (!mounted) return;
      setState(() {
        _isPinging = false;
        _pingErrorMessage = 'Ping failed: ${redactAuthCheckUrls(e.message)}';
      });
    } on HerdrRpcError catch (e) {
      if (!mounted) return;
      setState(() {
        _isPinging = false;
        _pingErrorMessage = redactAuthCheckUrls(
          'Ping rejected (${e.code}): ${e.message}',
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPinging = false;
        _pingErrorMessage = 'Ping failed: ${redactAuthCheckUrls('$e')}';
      });
    }
  }

  Future<void> _openEdit(MachineProfile machine) async {
    final deleted = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        settings: RouteSettings(name: '/machines/${machine.id}/edit'),
        builder: (_) => MachineFormScreen(
          controller: widget.controller,
          existingProfile: machine,
          onResetToMachines: widget.onResetToMachines,
        ),
      ),
    );
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    if (deleted == true) {
      Navigator.of(context).maybePop();
    } else {
      final updatedMachine = widget.controller.machineById(widget.machineId);
      if (updatedMachine == null) {
        if (!widget.controller.machineLoad.isBlocked) {
          Navigator.of(context).maybePop();
        } else {
          setState(() {});
        }
        return;
      }
      _maybeOpenFocusedModal(
        updatedMachine,
        widget.controller.stateFor(widget.machineId),
      );
    }
  }

  Future<void> _confirmForgetHostKey(MachineProfile machine) async {
    final sharingAll = widget.controller.profilesSharingHostPortKey(
      machine.hostPortKey,
    );
    final sharingOthers = widget.controller.profilesSharingHostPortKey(
      machine.hostPortKey,
      excludeMachineId: machine.id,
    );
    final confirmed = await showForgetKeyConfirmModal(
      context: context,
      hostPortKey: machine.hostPortKey,
      affectedProfiles: sharingOthers.isNotEmpty ? sharingAll : const [],
    );
    if (!mounted) return;
    if (!confirmed) {
      _maybeOpenFocusedModal(machine, widget.controller.stateFor(machine.id));
      return;
    }
    setState(() => _actionErrorMessage = null);
    try {
      await widget.controller.forgetHostKey(machine.hostPortKey);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _actionErrorMessage =
            'Failed to forget host key: ${redactAuthCheckUrls('$e')}';
      });
      await widget.controller.refreshKnownHostsOnly();
    } finally {
      if (mounted) {
        final currentMachine = widget.controller.machineById(widget.machineId);
        if (currentMachine != null) {
          _maybeOpenFocusedModal(
            currentMachine,
            widget.controller.stateFor(currentMachine.id),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Subscribe to route focus transitions so returning from Edit/Key Vault
    // triggers didChangeDependencies when this route becomes current again.
    ModalRoute.of(context);
    final viewportSize = MediaQuery.sizeOf(context);
    final isLandscape = viewportSize.width >= 600 && viewportSize.height < 500;
    final machine = widget.controller.machineById(widget.machineId);
    if (machine == null) {
      final fallbackTopBar = HerdrTopBar(
        compact: isLandscape,
        leading: [
          HerdrBackButton(
            compact: isLandscape,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
        title: const HerdrBarTitle('HOST DETAILS'),
      );
      if (widget.controller.machineLoad.status == MachineStoreStatus.locked) {
        return HerdrScaffold(
          appBar: fallbackTopBar,
          body: Align(
            alignment: Alignment.topCenter,
            child: HerdrBanner(
              inset: 12,
              tone: HerdrTone.warn,
              title: 'Secure storage temporarily unavailable',
              message: widget.controller.machineLoad.errorMessage,
              actions: [
                HerdrPrimaryButton(
                  label: 'RETRY',
                  onPressed: () => widget.controller.retryBlockedRead(),
                ),
              ],
            ),
          ),
        );
      }
      if (widget.controller.machineLoad.isBlocked) {
        return HerdrScaffold(
          appBar: fallbackTopBar,
          body: Align(
            alignment: Alignment.topCenter,
            child: HerdrBanner(
              inset: 12,
              tone: HerdrTone.danger,
              title: 'Saved machine store corrupted',
              message: widget.controller.machineLoad.errorMessage,
            ),
          ),
        );
      }
      return HerdrScaffold(
        appBar: fallbackTopBar,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final state = widget.controller.stateFor(machine.id);
    final pin = widget.controller.pinForHostPortKey(machine.hostPortKey);
    final isQuarantined = widget.controller.isHostPortKeyQuarantined(
      machine.hostPortKey,
    );
    final hasPinOrQuarantined = pin != null || isQuarantined;
    final knownHostsBlocked =
        widget.controller.areAllConnectionsBlockedByKnownHosts;
    final connectionsBlocked = widget.controller.isConnectionBlocked(machine);
    final openFeedHook =
        widget.onOpenFeedForHost ?? widget.controller.onOpenConnectedMachine;
    final canOpenFeed =
        openFeedHook != null &&
        !widget.controller.machineLoad.isBlocked &&
        !knownHostsBlocked &&
        !widget.controller.areAllConfiguredHostsBlockedByAuthStores &&
        !connectionsBlocked;
    final footerActions = _buildFooterActions(
      context,
      machine: machine,
      state: state,
      knownHostsBlocked: knownHostsBlocked,
      connectionsBlocked: connectionsBlocked,
      canOpenFeed: canOpenFeed,
      openFeedHook: openFeedHook,
    );

    return HerdrScaffold(
      appBar: HerdrTopBar(
        compact: isLandscape,
        leading: [
          HerdrBackButton(
            compact: isLandscape,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
        title: HerdrBarTitle(machine.name),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  HerdrSpacing.space12,
                  HerdrSpacing.space12,
                  HerdrSpacing.space12,
                  HerdrSpacing.space20,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_actionErrorMessage != null) ...[
                          HerdrBanner(
                            tone: HerdrTone.danger,
                            title: 'Action failed',
                            message: _actionErrorMessage,
                            actions: [
                              HerdrSecondaryButton(
                                label: 'Dismiss',
                                compact: true,
                                onPressed: () =>
                                    setState(() => _actionErrorMessage = null),
                              ),
                            ],
                          ),
                          const SizedBox(height: HerdrSpacing.space12),
                        ],
                        if (state.phase == ConnectionPhase.connected)
                          ..._buildConnectedContent(
                            context,
                            machine: machine,
                            state: state,
                            pin: pin,
                            isQuarantined: isQuarantined,
                            hasPinOrQuarantined: hasPinOrQuarantined,
                            knownHostsBlocked: knownHostsBlocked,
                          )
                        else if (state.phase == ConnectionPhase.error ||
                            state.phase == ConnectionPhase.reconnecting)
                          ..._buildErrorOrReconnectingContent(
                            context,
                            machine: machine,
                            state: state,
                            pin: pin,
                            isQuarantined: isQuarantined,
                            hasPinOrQuarantined: hasPinOrQuarantined,
                            knownHostsBlocked: knownHostsBlocked,
                          )
                        else
                          ..._buildDisconnectedOrPendingContent(
                            context,
                            machine: machine,
                            state: state,
                            pin: pin,
                            isQuarantined: isQuarantined,
                            hasPinOrQuarantined: hasPinOrQuarantined,
                            knownHostsBlocked: knownHostsBlocked,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          HerdrFooterBar(
            maxContentWidth: 532,
            compact: isLandscape,
            actions: footerActions,
          ),
        ],
      ),
    );
  }

  List<Widget> _buildFooterActions(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required bool knownHostsBlocked,
    required bool connectionsBlocked,
    required bool canOpenFeed,
    required FutureOr<void> Function(MachineProfile machine)? openFeedHook,
  }) {
    final editBtn = HerdrSecondaryButton(
      label: 'EDIT PROFILE',
      expanded: true,
      onPressed: () => _openEdit(machine),
    );
    final cancelBtn = HerdrSecondaryButton(
      label: 'CANCEL',
      expanded: true,
      onPressed: () => widget.controller.disconnectMachine(machine.id),
    );

    switch (state.phase) {
      case ConnectionPhase.connected:
        return [
          if (canOpenFeed)
            HerdrPrimaryButton(
              label: 'OPEN FEED',
              expanded: true,
              onPressed: () =>
                  unawaited(Future<void>.sync(() => openFeedHook!(machine))),
            ),
          HerdrSecondaryButton(
            label: _isPinging ? 'PINGING…' : 'PING NOW',
            expanded: true,
            onPressed: _isPinging ? null : () => _pingNow(machine),
          ),
          editBtn,
          HerdrDangerOutlineButton(
            label: 'DISCONNECT',
            expanded: true,
            onPressed: () => widget.controller.disconnectMachine(machine.id),
          ),
        ];
      case ConnectionPhase.disconnected:
        return [
          HerdrPrimaryButton(
            label: 'CONNECT',
            expanded: true,
            onPressed: (connectionsBlocked || knownHostsBlocked)
                ? null
                : () => _connectFromDetails(machine),
          ),
          editBtn,
        ];
      case ConnectionPhase.connecting:
        return [cancelBtn, editBtn];
      case ConnectionPhase.reconnecting:
        return [
          HerdrPrimaryButton(
            label: 'RETRY NOW',
            expanded: true,
            onPressed: (connectionsBlocked || knownHostsBlocked)
                ? null
                : () => _retryFromDetails(machine),
          ),
          cancelBtn,
          editBtn,
        ];
      case ConnectionPhase.awaitingHostKey:
        final isMismatch = state.hostKeyChallenge?.isMismatch == true;
        return [
          if (isMismatch)
            HerdrDangerButton(
              label: 'REVIEW KEY CHANGE',
              expanded: true,
              onPressed: knownHostsBlocked
                  ? null
                  : () => _openSecurityModal(
                      machine,
                      openedFromMismatchError: false,
                    ),
            )
          else
            HerdrPrimaryButton(
              label: 'VERIFY',
              expanded: true,
              onPressed: knownHostsBlocked
                  ? null
                  : () => _openSecurityModal(
                      machine,
                      openedFromMismatchError: false,
                    ),
            ),
          cancelBtn,
          editBtn,
        ];
      case ConnectionPhase.awaitingAuthCheck:
        return [
          HerdrPrimaryButton(
            label: 'OPEN TAILSCALE CHECK',
            expanded: true,
            onPressed: () =>
                _openSecurityModal(machine, openedFromMismatchError: false),
          ),
          cancelBtn,
          editBtn,
        ];
      case ConnectionPhase.awaitingCredential:
        return [
          HerdrPrimaryButton(
            label: 'UNLOCK',
            expanded: true,
            onPressed: connectionsBlocked
                ? null
                : () => _openSecurityModal(
                    machine,
                    openedFromMismatchError: false,
                  ),
          ),
          if (machine.authMode == AuthMode.privateKey)
            HerdrSecondaryButton(
              label: 'OPEN KEY VAULT',
              expanded: true,
              onPressed: () => Navigator.of(context).pushNamed('/keys'),
            ),
          cancelBtn,
          editBtn,
        ];
      case ConnectionPhase.error:
        final isMismatch =
            state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch;
        if (isMismatch) {
          return [
            HerdrDangerButton(
              label: 'REVIEW KEY CHANGE',
              expanded: true,
              onPressed: knownHostsBlocked
                  ? null
                  : () => _openSecurityModal(
                      machine,
                      openedFromMismatchError: true,
                    ),
            ),
            HerdrPrimaryButton(
              label: 'RETRY',
              expanded: true,
              onPressed: (connectionsBlocked || knownHostsBlocked)
                  ? null
                  : () => _retryFromDetails(machine),
            ),
            editBtn,
          ];
        }
        final isWrongStoredPassphrase = needsStoredPassphraseBypass(state);
        final isKeyError =
            state.error?.kind == HerdrTransportErrorKind.missingKey ||
            state.error?.kind == HerdrTransportErrorKind.keyDecryptFailed;
        return [
          if (isWrongStoredPassphrase)
            HerdrPrimaryButton(
              label: 'UNLOCK',
              expanded: true,
              onPressed: connectionsBlocked
                  ? null
                  : () => _retryFromDetails(
                      machine,
                      bypassStoredPassphrase: true,
                    ),
            )
          else
            HerdrPrimaryButton(
              label: 'RETRY',
              expanded: true,
              onPressed: (connectionsBlocked || knownHostsBlocked)
                  ? null
                  : () => _retryFromDetails(machine),
            ),
          if (machine.authMode == AuthMode.privateKey && isKeyError)
            HerdrSecondaryButton(
              label: 'OPEN KEY VAULT',
              expanded: true,
              onPressed: () => Navigator.of(context).pushNamed('/keys'),
            ),
          editBtn,
        ];
    }
  }

  /// `Status` row (`NAV.md` §4.0): the transport phase the header no longer
  /// carries as a pill.
  HerdrKeyValueRow _statusRow(MachineTransportState state) {
    final pill = statusPillForState(state);
    return HerdrKeyValueRow(
      label: 'Status',
      value: pill.label,
      valueWidget: Align(
        alignment: Alignment.centerLeft,
        child: HerdrStatusPill(
          tone: pill.tone,
          label: pill.label,
          showDot: true,
        ),
      ),
    );
  }

  /// `Auth Mode` value of a connected key host: the label and the inline
  /// accent `KEY VAULT ›` link (`NAV.md` §4.0).
  Widget _buildAuthModeWithKeyVault(
    BuildContext context,
    MachineProfile machine,
  ) {
    final tokens = context.herdrTheme;
    final selectedKey = _selectedKey(machine);
    return Row(
      children: [
        Flexible(
          child: Text(
            _authModeLabel(machine),
            style: tokens.textM.copyWith(
              color: tokens.fg,
              height: 1.3,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: HerdrSpacing.space8),
        HerdrInlineCliButton(
          label: 'KEY VAULT',
          variant: HerdrInlineCliButtonVariant.accent,
          icon: HerdrIconName.caretRight,
          minHeight: 24,
          onPressed: () => Navigator.of(context).pushNamed(
            selectedKey != null ? '/keys/${selectedKey.id}' : '/keys',
          ),
        ),
      ],
    );
  }

  List<Widget> _buildConnectedContent(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required KnownHostPin? pin,
    required bool isQuarantined,
    required bool hasPinOrQuarantined,
    required bool knownHostsBlocked,
  }) {
    final tokens = context.herdrTheme;
    final rtt = _lastPingRttOverride ?? state.lastPingRtt;
    final rttLabel = rtt != null ? '${rtt.inMilliseconds} ms' : '—';
    final bridgeSummary =
        state.bridgeTool != null && state.resolvedSocketPath != null
        ? '${state.bridgeTool!.wireValue} -> ${state.resolvedSocketPath}'
        : (state.resolvedSocketPath ?? 'default socket bridge');
    final rpcSummary =
        '${state.activeRpcCount == 0 && state.queuedRpcCount == 0 ? 'Idle' : 'Active'} • ${state.activeRpcCount}/6 in-flight'
        '${state.queuedRpcCount > 0 ? ' (${state.queuedRpcCount} queued)' : ''}';

    return [
      HerdrCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Protocol & Server',
                    style: tokens.textL.copyWith(
                      color: tokens.fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const HerdrStatusPill(tone: HerdrTone.ok, label: 'Protocol 22'),
              ],
            ),
            const SizedBox(height: HerdrSpacing.space10),
            HerdrKeyValueList(
              rows: [
                _statusRow(state),
                HerdrKeyValueRow(
                  label: 'Herdr Version',
                  value: state.serverVersion ?? '0.9.0',
                ),
                HerdrKeyValueRow(
                  label: 'Capabilities',
                  value: formatServerCapabilities(state.capabilities),
                  monospaceValue: true,
                ),
                HerdrKeyValueRow(
                  label: 'Auth Mode',
                  value: _authModeLabel(machine),
                  valueWidget: machine.authMode == AuthMode.privateKey
                      ? _buildAuthModeWithKeyVault(context, machine)
                      : null,
                ),
                HerdrKeyValueRow(
                  label: 'Endpoint',
                  value: formatMachineEndpoint(machine),
                  monospaceValue: true,
                ),
                HerdrKeyValueRow(
                  label: 'Last Ping RTT',
                  value: rttLabel,
                  valueWidget: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        rttLabel,
                        style: tokens.textS.copyWith(
                          color: tokens.fg,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (_pingErrorMessage != null) ...[
                        const SizedBox(height: HerdrSpacing.space4),
                        Text(
                          _pingErrorMessage!,
                          style: tokens.textS.copyWith(
                            color: tokens.danger,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: HerdrSpacing.space12),
      HerdrCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Multiplexed Channels',
                    style: tokens.textL.copyWith(
                      color: tokens.fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  '1 SSH TCP',
                  style: tokens.textS.copyWith(color: tokens.muted),
                ),
              ],
            ),
            const SizedBox(height: HerdrSpacing.space10),
            HerdrKeyValueList(
              rows: [
                HerdrKeyValueRow(label: 'RPC Exec Pool', value: rpcSummary),
                const HerdrKeyValueRow(
                  label: 'Channel 2 (Events)',
                  value: 'Subscribed • 24 global kinds',
                ),
                const HerdrKeyValueRow(
                  label: 'Keepalive',
                  value: '15 s interval (3 misses max)',
                ),
                HerdrKeyValueRow(
                  label: 'Socket Bridge',
                  value: bridgeSummary,
                  monospaceValue: true,
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: HerdrSpacing.space12),
      _buildHostKeyPinCard(
        context,
        machine: machine,
        pin: pin,
        isQuarantined: isQuarantined,
        hasPinOrQuarantined: hasPinOrQuarantined,
        knownHostsBlocked: knownHostsBlocked,
      ),
    ];
  }

  List<Widget> _buildErrorOrReconnectingContent(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required KnownHostPin? pin,
    required bool isQuarantined,
    required bool hasPinOrQuarantined,
    required bool knownHostsBlocked,
  }) {
    final tokens = context.herdrTheme;
    final isReconnecting = state.phase == ConnectionPhase.reconnecting;
    final key = _selectedKey(machine);
    final countdown = isReconnecting
        ? formatRetryCountdown(state.nextRetryAt, widget.controller.now())
        : '';
    final bannerTitle = isReconnecting
        ? 'Reconnecting (attempt #${state.attempt})'
        : formatTransportErrorTitle(state.error, authMode: machine.authMode);
    final rawMessage = state.error?.message ?? 'Connection interrupted.';
    final bannerMessage = '${redactAuthCheckUrls(rawMessage)}$countdown';
    final hints = troubleshootingHintsForError(
      state.error,
      authMode: machine.authMode,
    );

    return [
      HerdrBanner(
        tone: isReconnecting ? HerdrTone.warn : HerdrTone.danger,
        title: bannerTitle,
        message: bannerMessage,
      ),
      const SizedBox(height: HerdrSpacing.space12),
      HerdrCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Failure Details',
              style: tokens.textL.copyWith(
                color: tokens.fg,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: HerdrSpacing.space10),
            HerdrKeyValueList(
              rows: [
                _statusRow(state),
                HerdrKeyValueRow(
                  label: 'Endpoint',
                  value: formatMachineEndpoint(machine),
                  monospaceValue: true,
                ),
                HerdrKeyValueRow(
                  label: 'Auth Mode',
                  value: _authModeLabel(machine),
                ),
                if (key != null)
                  HerdrKeyValueRow(
                    label: 'Key FP',
                    value: key.fingerprintSha256,
                    monospaceValue: true,
                  ),
                if (machine.sessionName != null &&
                    machine.sessionName!.isNotEmpty)
                  HerdrKeyValueRow(
                    label: 'Session',
                    value: machine.sessionName!,
                    monospaceValue: true,
                  ),
                if (machine.customSocketPath != null &&
                    machine.customSocketPath!.isNotEmpty)
                  HerdrKeyValueRow(
                    label: 'Socket Path',
                    value: machine.customSocketPath!,
                    monospaceValue: true,
                  ),
                HerdrKeyValueRow(
                  label: 'Error Code',
                  value: state.error?.kind.name ?? 'reconnecting',
                  monospaceValue: true,
                ),
                if (state.error?.diagnostics != null &&
                    state.error!.diagnostics!.isNotEmpty)
                  HerdrKeyValueRow(
                    label: 'Details',
                    value: redactAuthCheckUrls(state.error!.diagnostics!),
                    monospaceValue: true,
                  ),
                HerdrKeyValueRow(
                  label: 'Auto-retry',
                  value: isReconnecting
                      ? 'Attempt #${state.attempt}$countdown'
                      : 'Disabled (fatal error)',
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: HerdrSpacing.space12),
      HerdrCard(
        variant: HerdrCardVariant.muted,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Troubleshooting',
              style: tokens.textL.copyWith(
                color: tokens.fg,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: HerdrSpacing.space8),
            for (var i = 0; i < hints.length; i++) ...[
              if (i > 0) const SizedBox(height: HerdrSpacing.space6),
              Text(
                '• ${hints[i]}',
                style: tokens.textS.copyWith(color: tokens.muted, height: 1.4),
              ),
            ],
          ],
        ),
      ),
      if (hasPinOrQuarantined) ...[
        const SizedBox(height: HerdrSpacing.space12),
        _buildHostKeyPinCard(
          context,
          machine: machine,
          pin: pin,
          isQuarantined: isQuarantined,
          hasPinOrQuarantined: hasPinOrQuarantined,
          knownHostsBlocked: knownHostsBlocked,
        ),
      ],
    ];
  }

  List<Widget> _buildDisconnectedOrPendingContent(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required KnownHostPin? pin,
    required bool isQuarantined,
    required bool hasPinOrQuarantined,
    required bool knownHostsBlocked,
  }) {
    final tokens = context.herdrTheme;
    final intentText = switch (state.intent) {
      ConnectionIntent.userDisconnected =>
        'userDisconnected (manual connect required)',
      ConnectionIntent.auto => 'auto (auto-connect enabled)',
      ConnectionIntent.manualActive => 'manualActive',
    };
    final pinSummary = isQuarantined
        ? 'Corrupt pin quarantined (clear or forget before connecting)'
        : pin != null
        ? '${pin.keyType} • ${pin.fingerprintSha256}'
        : 'Not pinned (will prompt TOFU on connect)';

    return [
      HerdrCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Target Summary',
              style: tokens.textL.copyWith(
                color: tokens.fg,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: HerdrSpacing.space10),
            HerdrKeyValueList(
              rows: [
                _statusRow(state),
                HerdrKeyValueRow(
                  label: 'Endpoint',
                  value: formatMachineEndpoint(machine),
                  monospaceValue: true,
                ),
                HerdrKeyValueRow(
                  label: 'Auth Mode',
                  value: _authModeLabel(machine),
                ),
                HerdrKeyValueRow(label: 'Intent', value: intentText),
                if (state.phase == ConnectionPhase.connecting)
                  HerdrKeyValueRow(
                    label: 'Stage',
                    value: formatSubStage(state.subStage),
                  ),
                HerdrKeyValueRow(
                  label: 'Host Key Pin',
                  value: pinSummary,
                  monospaceValue: pin != null,
                ),
              ],
            ),
          ],
        ),
      ),
      if (hasPinOrQuarantined) ...[
        const SizedBox(height: HerdrSpacing.space12),
        _buildHostKeyPinCard(
          context,
          machine: machine,
          pin: pin,
          isQuarantined: isQuarantined,
          hasPinOrQuarantined: hasPinOrQuarantined,
          knownHostsBlocked: knownHostsBlocked,
        ),
      ],
    ];
  }

  Widget _buildHostKeyPinCard(
    BuildContext context, {
    required MachineProfile machine,
    required KnownHostPin? pin,
    required bool isQuarantined,
    required bool hasPinOrQuarantined,
    required bool knownHostsBlocked,
  }) {
    final tokens = context.herdrTheme;
    final pillTone = isQuarantined
        ? HerdrTone.danger
        : pin != null
        ? HerdrTone.ok
        : HerdrTone.neutral;
    final pillLabel = isQuarantined
        ? 'Corrupt Pin'
        : pin != null
        ? 'Verified'
        : 'Not Pinned';
    final detailText = isQuarantined
        ? 'Corrupt known-host entry quarantined for ${machine.hostPortKey}. Forget Host Key to clear.'
        : pin != null
        ? '${pin.keyType} • ${pin.fingerprintSha256}'
        : 'No host key pinned for ${machine.hostPortKey}.';

    return HerdrCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Host Key Pin (TOFU)',
                  style: tokens.textL.copyWith(
                    color: tokens.fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              HerdrStatusPill(tone: pillTone, label: pillLabel),
            ],
          ),
          const SizedBox(height: HerdrSpacing.space8),
          Text(
            detailText,
            style: tokens.monoBody.copyWith(color: tokens.muted),
          ),
          if (hasPinOrQuarantined && !knownHostsBlocked) ...[
            const SizedBox(height: HerdrSpacing.space10),
            HerdrDangerOutlineButton(
              label: 'FORGET KEY',
              expanded: true,
              onPressed: () => _confirmForgetHostKey(machine),
            ),
          ],
        ],
      ),
    );
  }
}
