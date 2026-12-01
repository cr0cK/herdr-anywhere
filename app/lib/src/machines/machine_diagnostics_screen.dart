/// Reactive Machine Diagnostics screen (`/machines/:id/diagnostics`)
/// per `SSH.md` §7.4.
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

/// Displays live transport, protocol, pin, and error diagnostics for a machine.
class MachineDiagnosticsScreen extends StatefulWidget {
  const MachineDiagnosticsScreen({
    super.key,
    required this.controller,
    required this.machineId,
    this.onResetToMachines,
  });

  final MachineShellController controller;
  final String machineId;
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
  int? _lastPromptedHandshakeId;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _syncCountdownTimer();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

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
      // Only auto-pop when Diagnostics is current AND storage confirmed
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
    if (_modalOpen) return;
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
    final viewportSize = MediaQuery.sizeOf(context);
    final isLandscape = viewportSize.width >= 600 && viewportSize.height < 500;
    final machine = widget.controller.machineById(widget.machineId);
    if (machine == null) {
      final fallbackTopBar = HerdrTopBar(
        compact: isLandscape,
        leading: [
          HerdrTopBarCellButton(
            label: '‹ HOSTS',
            semanticLabel: 'Back',
            compact: isLandscape,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
        middle: Align(
          alignment: Alignment.centerLeft,
          child: HerdrTopBarCellButton(
            label: 'DIAGNOSTICS',
            active: true,
            compact: isLandscape,
          ),
        ),
      );
      if (widget.controller.machineLoad.status == MachineStoreStatus.locked) {
        return HerdrScaffold(
          appBar: fallbackTopBar,
          body: Padding(
            padding: const EdgeInsets.all(HerdrSpacing.space12),
            child: HerdrBanner(
              tone: HerdrTone.warn,
              title: 'Secure storage temporarily unavailable',
              message: widget.controller.machineLoad.errorMessage,
              actions: [
                HerdrPrimaryButton(
                  label: 'Retry Read',
                  compact: true,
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
          body: Padding(
            padding: const EdgeInsets.all(HerdrSpacing.space12),
            child: HerdrBanner(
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
    final pill = statusPillForState(state);
    final pin = widget.controller.pinForHostPortKey(machine.hostPortKey);
    final isQuarantined = widget.controller.isHostPortKeyQuarantined(
      machine.hostPortKey,
    );
    final hasPinOrQuarantined = pin != null || isQuarantined;
    final connectionsBlocked = widget.controller.isConnectionBlocked(machine);

    return HerdrScaffold(
      appBar: HerdrTopBar(
        compact: isLandscape,
        leading: [
          HerdrTopBarCellButton(
            label: '‹ HOSTS',
            semanticLabel: 'Back',
            compact: isLandscape,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
        middle: Align(
          alignment: Alignment.centerLeft,
          child: HerdrTopBarCellButton(
            label: 'DIAG: ${machine.name}',
            active: true,
            compact: isLandscape,
          ),
        ),
        trailing: [
          if (_selectedKey(machine) case final SshKeyEntry key
              when state.phase == ConnectionPhase.connected)
            HerdrTopBarCellButton(
              label: 'KEY VAULT',
              compact: isLandscape,
              onPressed: () =>
                  Navigator.of(context).pushNamed('/keys/${key.id}'),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HerdrSpacing.space8,
              ),
              child: Center(
                child: HerdrStatusPill(
                  tone: pill.tone,
                  label: pill.label,
                  showDot: true,
                ),
              ),
            ),
        ],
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
            if (_actionErrorMessage != null) ...[
              HerdrBanner(
                tone: HerdrTone.danger,
                title: 'Action failed',
                message: _actionErrorMessage,
                actions: [
                  HerdrSecondaryButton(
                    label: 'Dismiss',
                    compact: true,
                    onPressed: () => setState(() => _actionErrorMessage = null),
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
                connectionsBlocked: connectionsBlocked,
              )
            else
              ..._buildDisconnectedOrPendingContent(
                context,
                machine: machine,
                state: state,
                pin: pin,
                isQuarantined: isQuarantined,
                hasPinOrQuarantined: hasPinOrQuarantined,
                connectionsBlocked: connectionsBlocked,
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildConnectedContent(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required KnownHostPin? pin,
    required bool isQuarantined,
    required bool hasPinOrQuarantined,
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
                    style: TextStyle(
                      color: tokens.fg,
                      fontSize: 15,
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
                        style: TextStyle(
                          color: tokens.fg,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (_pingErrorMessage != null) ...[
                        const SizedBox(height: HerdrSpacing.space4),
                        Text(
                          _pingErrorMessage!,
                          style: TextStyle(
                            color: tokens.danger,
                            fontSize: 12,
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
                    style: TextStyle(
                      color: tokens.fg,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  '1 SSH TCP',
                  style: TextStyle(color: tokens.muted, fontSize: 12),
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
      ),
      const SizedBox(height: HerdrSpacing.space12),
      Row(
        children: [
          Expanded(
            child: HerdrPrimaryButton(
              label: _isPinging ? 'Pinging…' : 'Ping Now',
              expanded: true,
              onPressed: _isPinging ? null : () => _pingNow(machine),
            ),
          ),
          const SizedBox(width: HerdrSpacing.space8),
          Expanded(
            child: HerdrSecondaryButton(
              label: 'Edit Profile',
              expanded: true,
              onPressed: () => _openEdit(machine),
            ),
          ),
        ],
      ),
      const SizedBox(height: HerdrSpacing.space10),
      HerdrDangerOutlineButton(
        label: 'Disconnect',
        expanded: true,
        onPressed: () => widget.controller.disconnectMachine(machine.id),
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
    required bool connectionsBlocked,
  }) {
    final tokens = context.herdrTheme;
    final isReconnecting = state.phase == ConnectionPhase.reconnecting;
    final isMismatch =
        state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch;
    final isKeyError =
        state.error?.kind == HerdrTransportErrorKind.missingKey ||
        state.error?.kind == HerdrTransportErrorKind.keyDecryptFailed;
    final key = _selectedKey(machine);
    final bypassStoredPassphrase = needsStoredPassphraseBypass(state);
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
              style: TextStyle(
                color: tokens.fg,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: HerdrSpacing.space10),
            HerdrKeyValueList(
              rows: [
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
              style: TextStyle(
                color: tokens.fg,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: HerdrSpacing.space8),
            for (var i = 0; i < hints.length; i++) ...[
              if (i > 0) const SizedBox(height: HerdrSpacing.space6),
              Text(
                '• ${hints[i]}',
                style: TextStyle(
                  color: tokens.muted,
                  fontSize: 12.5,
                  height: 1.4,
                ),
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
        ),
      ],
      const SizedBox(height: HerdrSpacing.space12),
      if (isKeyError) ...[
        Wrap(
          spacing: HerdrSpacing.space8,
          runSpacing: HerdrSpacing.space8,
          children: [
            if (bypassStoredPassphrase)
              HerdrPrimaryButton(
                label: 'Unlock',
                onPressed: connectionsBlocked
                    ? null
                    : () => widget.controller.retryInteractive(
                        machine,
                        bypassStoredPassphrase: true,
                      ),
              ),
            HerdrSecondaryButton(
              label: 'Open Key Vault',
              onPressed: () => Navigator.of(context).pushNamed('/keys'),
            ),
          ],
        ),
        const SizedBox(height: HerdrSpacing.space8),
      ],
      if (isMismatch) ...[
        Row(
          children: [
            Expanded(
              child: HerdrDangerButton(
                label: 'Review Key Change',
                expanded: true,
                onPressed: () =>
                    _openSecurityModal(machine, openedFromMismatchError: true),
              ),
            ),
            const SizedBox(width: HerdrSpacing.space8),
            Expanded(
              child: HerdrSecondaryButton(
                label: 'Edit Profile',
                expanded: true,
                onPressed: () => _openEdit(machine),
              ),
            ),
          ],
        ),
        const SizedBox(height: HerdrSpacing.space8),
        HerdrPrimaryButton(
          label: 'RETRY',
          expanded: true,
          onPressed: connectionsBlocked
              ? null
              : () => widget.controller.retryInteractive(machine),
        ),
      ] else
        Row(
          children: [
            Expanded(
              child: HerdrPrimaryButton(
                label: isReconnecting ? 'Retry Now' : 'RETRY',
                expanded: true,
                onPressed: connectionsBlocked
                    ? null
                    : () => widget.controller.retryInteractive(
                        machine,
                        bypassStoredPassphrase: bypassStoredPassphrase,
                      ),
              ),
            ),
            const SizedBox(width: HerdrSpacing.space8),
            Expanded(
              child: HerdrSecondaryButton(
                label: 'Edit Profile',
                expanded: true,
                onPressed: () => _openEdit(machine),
              ),
            ),
          ],
        ),
    ];
  }

  List<Widget> _buildDisconnectedOrPendingContent(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required KnownHostPin? pin,
    required bool isQuarantined,
    required bool hasPinOrQuarantined,
    required bool connectionsBlocked,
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
              style: TextStyle(
                color: tokens.fg,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: HerdrSpacing.space10),
            HerdrKeyValueList(
              rows: [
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
        ),
      ],
      const SizedBox(height: HerdrSpacing.space12),
      Row(
        children: [
          Expanded(
            child: switch (state.phase) {
              ConnectionPhase.disconnected => HerdrPrimaryButton(
                label: 'Connect',
                expanded: true,
                onPressed: connectionsBlocked
                    ? null
                    : () => widget.controller.connectInteractive(machine),
              ),
              ConnectionPhase.connecting => HerdrSecondaryButton(
                label: 'Cancel',
                expanded: true,
                onPressed: () =>
                    widget.controller.disconnectMachine(machine.id),
              ),
              ConnectionPhase.awaitingCredential => HerdrPrimaryButton(
                label: 'Unlock',
                expanded: true,
                onPressed: connectionsBlocked
                    ? null
                    : () => _openSecurityModal(
                        machine,
                        openedFromMismatchError: false,
                      ),
              ),
              ConnectionPhase.awaitingHostKey => HerdrPrimaryButton(
                label: state.hostKeyChallenge?.isMismatch == true
                    ? 'Inspect Mismatch'
                    : 'Verify Host Key',
                expanded: true,
                onPressed: () =>
                    _openSecurityModal(machine, openedFromMismatchError: false),
              ),
              ConnectionPhase.awaitingAuthCheck => HerdrPrimaryButton(
                label: 'Tailscale Check',
                expanded: true,
                onPressed: () =>
                    _openSecurityModal(machine, openedFromMismatchError: false),
              ),
              ConnectionPhase.connected ||
              ConnectionPhase.reconnecting ||
              ConnectionPhase.error => const SizedBox.shrink(),
            },
          ),
          const SizedBox(width: HerdrSpacing.space8),
          Expanded(
            child: HerdrSecondaryButton(
              label: 'Edit Profile',
              expanded: true,
              onPressed: () => _openEdit(machine),
            ),
          ),
        ],
      ),
    ];
  }

  Widget _buildHostKeyPinCard(
    BuildContext context, {
    required MachineProfile machine,
    required KnownHostPin? pin,
    required bool isQuarantined,
    required bool hasPinOrQuarantined,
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
                  style: TextStyle(
                    color: tokens.fg,
                    fontSize: 15,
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
          if (hasPinOrQuarantined) ...[
            const SizedBox(height: HerdrSpacing.space10),
            HerdrSecondaryButton(
              label: 'Forget Host Key',
              compact: true,
              expanded: true,
              onPressed: () => _confirmForgetHostKey(machine),
            ),
          ],
        ],
      ),
    );
  }
}
