/// Primary `/machines` screen (`MACHINES-EMPTY`, `MACHINES-LIST`, storage
/// error banners, and `known_hosts` fail-closed banners) per `SSH.md` §7.1.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'machine_diagnostics_screen.dart';
import 'machine_form_screen.dart';
import 'machine_formatting.dart';
import 'machine_shell_controller.dart';
import 'security_modals.dart';

/// Root Machine Management screen displaying configured hosts, storage health
/// banners, and quick connection controls.
class MachinesScreen extends StatefulWidget {
  const MachinesScreen({
    super.key,
    required this.controller,
  });

  final MachineShellController controller;

  @override
  State<MachinesScreen> createState() => _MachinesScreenState();
}

class _MachinesScreenState extends State<MachinesScreen> {
  bool _modalOpen = false;
  int? _lastPromptedHandshakeId;
  String? _lastPromptedMachineId;
  String? _recoveryErrorMessage;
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

  void _onControllerChanged() {
    if (!mounted) return;
    _syncCountdownTimer();
    setState(() {});
    _maybeOpenFocusedModal();
  }

  void _syncCountdownTimer() {
    final needsTicker = widget.controller.machines.any((m) {
      final st = widget.controller.stateFor(m.id);
      return st.phase == ConnectionPhase.reconnecting && st.nextRetryAt != null;
    });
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

  void _maybeOpenFocusedModal() {
    if (_modalOpen) return;
    final focusedId = widget.controller.focusedMachineId;
    if (focusedId == null) return;

    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;

    final machine = widget.controller.machineById(focusedId);
    if (machine == null) return;

    final state = widget.controller.stateFor(machine.id);
    if (state.phase == ConnectionPhase.awaitingHostKey &&
        state.hostKeyChallenge != null) {
      final hsId = state.hostKeyChallenge!.handshakeId;
      if (_lastPromptedMachineId == machine.id &&
          _lastPromptedHandshakeId == hsId) {
        return;
      }
      _lastPromptedMachineId = machine.id;
      _lastPromptedHandshakeId = hsId;
      unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
    } else if (state.phase == ConnectionPhase.awaitingAuthCheck &&
        state.authCheck != null) {
      final hsId = state.authCheck!.handshakeId;
      if (_lastPromptedMachineId == machine.id &&
          _lastPromptedHandshakeId == hsId) {
        return;
      }
      _lastPromptedMachineId = machine.id;
      _lastPromptedHandshakeId = hsId;
      unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
    }
  }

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
      _lastPromptedMachineId = null;
      _lastPromptedHandshakeId = null;
    }
  }

  Future<void> _openAddMachine() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        settings: const RouteSettings(name: '/machines/new'),
        builder: (_) => MachineFormScreen(controller: widget.controller),
      ),
    );
    if (mounted) _maybeOpenFocusedModal();
  }

  Future<void> _openEditMachine(MachineProfile machine) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        settings: RouteSettings(name: '/machines/${machine.id}/edit'),
        builder: (_) => MachineFormScreen(
          controller: widget.controller,
          existingProfile: machine,
        ),
      ),
    );
    if (mounted) _maybeOpenFocusedModal();
  }

  Future<void> _openDiagnostics(MachineProfile machine) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: '/machines/${machine.id}/diagnostics'),
        builder: (_) => MachineDiagnosticsScreen(
          controller: widget.controller,
          machineId: machine.id,
        ),
      ),
    );
    if (mounted) _maybeOpenFocusedModal();
  }

  void _onTapCard(MachineProfile machine, MachineTransportState state) {
    switch (state.phase) {
      case ConnectionPhase.connected:
        final hook = widget.controller.onOpenConnectedMachine;
        if (hook != null) {
          hook(machine);
        } else {
          unawaited(_openDiagnostics(machine));
        }
      case ConnectionPhase.awaitingHostKey:
      case ConnectionPhase.awaitingAuthCheck:
        unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
      case ConnectionPhase.disconnected:
      case ConnectionPhase.connecting:
      case ConnectionPhase.reconnecting:
      case ConnectionPhase.error:
        unawaited(_openDiagnostics(machine));
    }
  }

  Future<void> _confirmResetMachinesStore() async {
    final confirmed = await showHerdrConfirmModal(
      context: context,
      title: 'Reset Corrupted Store?',
      message:
          'This permanently wipes the unreadable herdr_anywhere.v1.machines blob so you can add machines again. Pinned host keys are unaffected unless cleared separately.',
      confirmLabel: 'Reset Store',
    );
    if (!mounted) return;
    if (!confirmed) {
      _maybeOpenFocusedModal();
      return;
    }
    setState(() => _recoveryErrorMessage = null);
    try {
      await widget.controller.resetCorruptedMachines();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recoveryErrorMessage =
            'Failed to reset machines store: ${redactAuthCheckUrls('$e')}';
      });
    } finally {
      if (mounted) _maybeOpenFocusedModal();
    }
  }

  Future<void> _confirmClearCorruptPin(String hostPortKey) async {
    final confirmed = await showHerdrConfirmModal(
      context: context,
      title: 'Clear Corrupt Pin for "$hostPortKey"?',
      message:
          'This removes the unreadable known_hosts entry for $hostPortKey and disconnects any active session for that host so the next connection runs clean TOFU verification.',
      confirmLabel: 'Clear Corrupt Pin',
    );
    if (!mounted) return;
    if (!confirmed) {
      _maybeOpenFocusedModal();
      return;
    }
    setState(() => _recoveryErrorMessage = null);
    try {
      await widget.controller.clearCorruptPin(hostPortKey);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recoveryErrorMessage =
            'Failed to clear corrupt pin for $hostPortKey: ${redactAuthCheckUrls('$e')}';
      });
      await widget.controller.refreshKnownHostsOnly();
    } finally {
      if (mounted) _maybeOpenFocusedModal();
    }
  }

  Future<void> _confirmResetKnownHosts() async {
    final confirmed = await showHerdrConfirmModal(
      context: context,
      title: 'Reset Known Hosts?',
      message:
          'This permanently wipes the unreadable herdr_anywhere.v1.known_hosts blob and disconnects active sessions. All hosts will require TOFU verification again on next connect.',
      confirmLabel: 'Reset Known Hosts',
    );
    if (!mounted) return;
    if (!confirmed) {
      _maybeOpenFocusedModal();
      return;
    }
    setState(() => _recoveryErrorMessage = null);
    try {
      await widget.controller.resetCorruptedKnownHosts();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recoveryErrorMessage =
            'Failed to reset known_hosts store: ${redactAuthCheckUrls('$e')}';
      });
      await widget.controller.refreshKnownHostsOnly();
    } finally {
      if (mounted) _maybeOpenFocusedModal();
    }
  }

  @override
  Widget build(BuildContext context) {
    final machineLoad = widget.controller.machineLoad;
    final knownHostLoad = widget.controller.knownHostLoad;
    final machines = widget.controller.machines;
    final connectionsBlocked =
        widget.controller.areAllConnectionsBlockedByKnownHosts;

    final connectedCount = machines
        .where(
          (m) =>
              widget.controller.stateFor(m.id).phase ==
              ConnectionPhase.connected,
        )
        .length;

    final subtitle = switch (machineLoad.status) {
      MachineStoreStatus.corrupt => 'Secure storage unreadable',
      MachineStoreStatus.locked => 'Storage locked',
      MachineStoreStatus.partialError =>
        '${machines.length} ${machines.length == 1 ? 'host' : 'hosts'} • partial load warning',
      MachineStoreStatus.ready =>
        machines.isEmpty
            ? 'Tailscale SSH • Protocol 22'
            : '${machines.length} ${machines.length == 1 ? 'host' : 'hosts'} • $connectedCount connected',
    };

    final showReconnectAll = machines.isNotEmpty || machineLoad.isBlocked;

    return HerdrScaffold(
      appBar: HerdrAppBar(
        title: 'Machines',
        subtitle: subtitle,
        automaticallyImplyLeading: false,
        actions: [
          if (showReconnectAll)
            HerdrSecondaryButton(
              label: 'Reconnect All',
              compact: true,
              onPressed: widget.controller.canReconnectAll
                  ? widget.controller.reconnectAll
                  : null,
            ),
          HerdrIconButton(
            icon: Icons.add,
            tooltip: 'Add Machine',
            semanticLabel: 'Add Machine',
            onPressed: widget.controller.canAddMachine ? _openAddMachine : null,
          ),
        ],
      ),
      body: widget.controller.isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                HerdrSpacing.space16,
                HerdrSpacing.space14,
                HerdrSpacing.space16,
                HerdrSpacing.space20,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_recoveryErrorMessage != null) ...[
                    HerdrBanner(
                      tone: HerdrTone.danger,
                      title: 'Storage action failed',
                      message: _recoveryErrorMessage,
                      actions: [
                        HerdrSecondaryButton(
                          label: 'Dismiss',
                          compact: true,
                          onPressed: () {
                            setState(() => _recoveryErrorMessage = null);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: HerdrSpacing.space10),
                  ],
                  ..._buildStorageBanners(
                    context,
                    machineLoad: machineLoad,
                    knownHostLoad: knownHostLoad,
                  ),
                  if (!machineLoad.isBlocked && machines.isEmpty)
                    _buildEmptyState(context)
                  else if (!machineLoad.isBlocked)
                    for (var i = 0; i < machines.length; i++) ...[
                      if (i > 0) const SizedBox(height: HerdrSpacing.space12),
                      _buildMachineCard(
                        context,
                        machine: machines[i],
                        state: widget.controller.stateFor(machines[i].id),
                        connectionsBlocked: connectionsBlocked,
                      ),
                    ],
                ],
              ),
            ),
    );
  }

  List<Widget> _buildStorageBanners(
    BuildContext context, {
    required MachineLoadResult machineLoad,
    required KnownHostLoadResult knownHostLoad,
  }) {
    final banners = <Widget>[];

    switch (machineLoad.status) {
      case MachineStoreStatus.corrupt:
        banners.add(
          HerdrBanner(
            tone: HerdrTone.danger,
            title: 'Saved machine store is corrupted',
            message:
                '0 profiles could be decoded from secure storage. Adding machines and connecting are disabled until the unreadable store is reset.',
            actions: [
              HerdrDangerButton(
                label: 'Reset Corrupted Store',
                compact: true,
                onPressed: _confirmResetMachinesStore,
              ),
            ],
          ),
        );
      case MachineStoreStatus.locked:
        banners.add(
          HerdrBanner(
            tone: HerdrTone.warn,
            title: 'Secure storage temporarily unavailable',
            message:
                'iOS Keychain / Android Keystore could not be unlocked right now. Adding or connecting machines is paused until storage unlocks.',
            actions: [
              HerdrPrimaryButton(
                label: 'Retry Read',
                compact: true,
                onPressed: widget.controller.retryBlockedRead,
              ),
            ],
          ),
        );
      case MachineStoreStatus.partialError:
        if (!widget.controller.machinesErrorDismissed) {
          final qCount = machineLoad.quarantined.length;
          final validCount = machineLoad.machines.length;
          banners.add(
            HerdrBanner(
              tone: HerdrTone.warn,
              title:
                  '$qCount invalid machine ${qCount == 1 ? 'record' : 'records'} skipped',
              message:
                  '$validCount valid machine ${validCount == 1 ? 'profile was' : 'profiles were'} loaded below. Unparseable fields in the skipped entry were quarantined without wiping saved machines.',
              actions: [
                HerdrSecondaryButton(
                  label: 'Dismiss',
                  compact: true,
                  onPressed: widget.controller.dismissMachinesError,
                ),
              ],
            ),
          );
        }
      case MachineStoreStatus.ready:
        break;
    }

    switch (knownHostLoad.status) {
      case KnownHostStoreStatus.corrupt:
        banners.add(
          HerdrBanner(
            tone: HerdrTone.danger,
            title: 'Known hosts store is corrupted',
            message:
                'Connections are disabled (fail-closed) until the unreadable herdr_anywhere.v1.known_hosts store is reset.',
            actions: [
              HerdrDangerButton(
                label: 'Reset Known Hosts',
                compact: true,
                onPressed: _confirmResetKnownHosts,
              ),
            ],
          ),
        );
      case KnownHostStoreStatus.locked:
        banners.add(
          HerdrBanner(
            tone: HerdrTone.warn,
            title: 'Known hosts storage temporarily unavailable',
            message:
                'Connections are paused (fail-closed) until secure storage unlocks.',
            actions: [
              HerdrPrimaryButton(
                label: 'Retry Read',
                compact: true,
                onPressed: widget.controller.retryBlockedRead,
              ),
            ],
          ),
        );
      case KnownHostStoreStatus.partialQuarantine:
        final visibleKeys = widget.controller.visibleQuarantinedPins.toList()
          ..sort();
        for (final key in visibleKeys) {
          banners.add(
            HerdrBanner(
              tone: HerdrTone.warn,
              title: 'Corrupt host key pin quarantined ($key)',
              message:
                  'Connections to $key are blocked until the corrupt pin entry is cleared. Other valid hosts remain usable.',
              actions: [
                HerdrPrimaryButton(
                  label: 'Clear Corrupt Pin',
                  compact: true,
                  onPressed: () => _confirmClearCorruptPin(key),
                ),
                HerdrSecondaryButton(
                  label: 'Dismiss',
                  compact: true,
                  onPressed: () => widget.controller.dismissQuarantinedPin(key),
                ),
              ],
            ),
          );
        }
      case KnownHostStoreStatus.ready:
        break;
    }

    if (banners.isEmpty) return const <Widget>[];
    return [
      for (var i = 0; i < banners.length; i++) ...[
        if (i > 0) const SizedBox(height: HerdrSpacing.space10),
        banners[i],
      ],
      const SizedBox(height: HerdrSpacing.space12),
    ];
  }

  Widget _buildEmptyState(BuildContext context) {
    final tokens = context.herdrTheme;
    return HerdrCard(
      padding: const EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space16,
        vertical: HerdrSpacing.space20,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          const HerdrStatusPill(
            tone: HerdrTone.neutral,
            label: 'No saved hosts',
          ),
          const SizedBox(height: HerdrSpacing.space12),
          Text(
            'Connect to your Herdr machines',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: tokens.fg,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: HerdrSpacing.space8),
          Text(
            'Add a machine on your active Tailscale network with Tailscale SSH enabled (tailscale up --ssh). No extra host daemon or SSH keys required.',
            textAlign: TextAlign.center,
            style: TextStyle(color: tokens.muted, fontSize: 12.5, height: 1.45),
          ),
          const SizedBox(height: HerdrSpacing.space14),
          HerdrPrimaryButton(
            label: 'Add Machine',
            expanded: true,
            onPressed: _openAddMachine,
          ),
        ],
      ),
    );
  }

  Widget _buildMachineCard(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required bool connectionsBlocked,
  }) {
    final tokens = context.herdrTheme;
    final pill = statusPillForState(state);
    final hasSession =
        machine.sessionName != null && machine.sessionName!.isNotEmpty;
    final hasCustomSocket =
        machine.customSocketPath != null &&
        machine.customSocketPath!.isNotEmpty;
    final targetLine =
        '${formatMachineTarget(machine)}${hasSession ? ' • session: ${machine.sessionName}' : ''}';

    final socketLabel = hasCustomSocket
        ? 'custom sock'
        : hasSession
        ? 'session: ${machine.sessionName}'
        : 'default sock';

    final Widget statusSubtitle;
    if (state.phase == ConnectionPhase.connected) {
      final rttSuffix = state.lastPingRtt != null
          ? ' • ${state.lastPingRtt!.inMilliseconds} ms'
          : '';
      statusSubtitle = Row(
        children: [
          Expanded(
            child: Text(
              'herdr ${state.serverVersion ?? '0.9.0'} • p22$rttSuffix',
              style: TextStyle(color: tokens.muted, fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: HerdrSpacing.space8),
          Flexible(
            child: Text(
              socketLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: tokens.muted, fontSize: 12),
            ),
          ),
        ],
      );
    } else {
      final detailText = switch (state.phase) {
        ConnectionPhase.connecting => formatSubStage(state.subStage),
        ConnectionPhase.reconnecting =>
          '${redactAuthCheckUrls(state.error?.message ?? 'Transient failure')}${formatRetryCountdown(state.nextRetryAt, widget.controller.now())}',
        ConnectionPhase.awaitingHostKey =>
          state.hostKeyChallenge?.isMismatch == true
              ? 'Host key mismatch requires review'
              : 'Verify SSH host key (TOFU)',
        ConnectionPhase.awaitingAuthCheck => 'Tailscale SSH check mode pending',
        ConnectionPhase.error =>
          state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch
              ? 'Host key mismatch detected on reconnect'
              : redactAuthCheckUrls(
                  state.error?.message ?? 'Connection error',
                ),
        ConnectionPhase.disconnected =>
          state.diagnosticsNote == 'hostKeyRejected'
              ? 'Host key verification cancelled'
              : 'Disconnected',
        ConnectionPhase.connected => '',
      };
      statusSubtitle = Text(
        detailText,
        style: TextStyle(color: tokens.muted, fontSize: 12),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }

    final Widget primaryAction = switch (state.phase) {
      ConnectionPhase.connected => HerdrPrimaryButton(
        label: 'Diagnostics',
        compact: true,
        expanded: true,
        onPressed: () => _openDiagnostics(machine),
      ),
      ConnectionPhase.disconnected => HerdrPrimaryButton(
        label: 'Connect',
        compact: true,
        expanded: true,
        onPressed: connectionsBlocked
            ? null
            : () => widget.controller.connectInteractive(machine),
      ),
      ConnectionPhase.connecting => HerdrSecondaryButton(
        label: 'Cancel',
        compact: true,
        expanded: true,
        onPressed: () => widget.controller.disconnectMachine(machine.id),
      ),
      ConnectionPhase.reconnecting => HerdrPrimaryButton(
        label: 'Retry Now',
        compact: true,
        expanded: true,
        onPressed: connectionsBlocked
            ? null
            : () => widget.controller.retryInteractive(machine),
      ),
      ConnectionPhase.awaitingHostKey =>
        state.hostKeyChallenge?.isMismatch == true
            ? HerdrDangerButton(
                label: 'Inspect Mismatch',
                compact: true,
                expanded: true,
                onPressed: () => _openSecurityModal(
                  machine,
                  openedFromMismatchError: false,
                ),
              )
            : HerdrPrimaryButton(
                label: 'Verify Host Key',
                compact: true,
                expanded: true,
                onPressed: () => _openSecurityModal(
                  machine,
                  openedFromMismatchError: false,
                ),
              ),
      ConnectionPhase.awaitingAuthCheck => HerdrPrimaryButton(
        label: 'Tailscale Check',
        compact: true,
        expanded: true,
        onPressed: () =>
            _openSecurityModal(machine, openedFromMismatchError: false),
      ),
      ConnectionPhase.error =>
        state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch
            ? HerdrDangerButton(
                label: 'Inspect Mismatch',
                compact: true,
                expanded: true,
                onPressed: () => _openSecurityModal(
                  machine,
                  openedFromMismatchError: true,
                ),
              )
            : HerdrPrimaryButton(
                label: 'Retry',
                compact: true,
                expanded: true,
                onPressed: connectionsBlocked
                    ? null
                    : () => widget.controller.retryInteractive(machine),
              ),
    };

    return HerdrCard(
      onTap: () => _onTapCard(machine, state),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      machine.name,
                      style: TextStyle(
                        color: tokens.fg,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: HerdrSpacing.space4),
                    Text(
                      targetLine,
                      style: tokens.monoBody.copyWith(color: tokens.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: HerdrSpacing.space10),
              HerdrStatusPill(
                tone: pill.tone,
                label: pill.label,
                showDot: true,
              ),
            ],
          ),
          const SizedBox(height: HerdrSpacing.space10),
          statusSubtitle,
          const SizedBox(height: HerdrSpacing.space10),
          Row(
            children: [
              Expanded(child: primaryAction),
              const SizedBox(width: HerdrSpacing.space8),
              Expanded(
                child: HerdrSecondaryButton(
                  label: 'Edit',
                  compact: true,
                  expanded: true,
                  onPressed: () => _openEditMachine(machine),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
