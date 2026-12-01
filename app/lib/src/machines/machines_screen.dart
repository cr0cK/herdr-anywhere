/// Primary `/machines` screen (`MACHINES-EMPTY`, `MACHINES-LIST`, storage
/// error banners, and `known_hosts` fail-closed banners) per `SSH.md` §7.1.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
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
    this.sessionStore,
    this.onOpenFeed,
    this.onOpenFeedForHost,
    this.onResetToMachines,
  });

  final MachineShellController controller;
  final SessionStoreController? sessionStore;
  final VoidCallback? onOpenFeed;
  final void Function(String machineId)? onOpenFeedForHost;
  final VoidCallback? onResetToMachines;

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
    widget.sessionStore?.addListener(_onSessionChanged);
    _syncCountdownTimer();
  }

  @override
  void didUpdateWidget(MachinesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionStore != widget.sessionStore) {
      oldWidget.sessionStore?.removeListener(_onSessionChanged);
      widget.sessionStore?.addListener(_onSessionChanged);
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    widget.controller.removeListener(_onControllerChanged);
    widget.sessionStore?.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(() {});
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
    if (state.phase == ConnectionPhase.awaitingCredential &&
        widget.controller.isConnectionBlocked(machine)) {
      return;
    }
    final handshakeId = interactiveSecurityHandshakeId(state);
    if (handshakeId == null ||
        (_lastPromptedMachineId == machine.id &&
            _lastPromptedHandshakeId == handshakeId)) {
      return;
    }
    _lastPromptedMachineId = machine.id;
    _lastPromptedHandshakeId = handshakeId;
    unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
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
        builder: (_) => MachineFormScreen(
          controller: widget.controller,
          onOpenFeedForHost: widget.onOpenFeedForHost,
          onResetToMachines: widget.onResetToMachines,
        ),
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
          onOpenFeedForHost: widget.onOpenFeedForHost,
          onResetToMachines: widget.onResetToMachines,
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
          onResetToMachines: widget.onResetToMachines,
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
      case ConnectionPhase.awaitingCredential:
        if (!widget.controller.isConnectionBlocked(machine)) {
          unawaited(
            _openSecurityModal(machine, openedFromMismatchError: false),
          );
        }
      case ConnectionPhase.disconnected:
      case ConnectionPhase.connecting:
      case ConnectionPhase.reconnecting:
      case ConnectionPhase.error:
        unawaited(_openDiagnostics(machine));
    }
  }

  Future<void> _confirmResetCredentialsStore() async {
    final confirmed = await showHerdrConfirmModal(
      context: context,
      title: 'Reset Saved Passwords?',
      message: 'This removes all saved SSH passwords. You can enter them again when connecting.',
      confirmLabel: 'Reset Saved Passwords',
    );
    if (!mounted) return;
    if (confirmed) {
      setState(() => _recoveryErrorMessage = null);
      try {
        await widget.controller.resetCorruptedCredentialsStore();
      } catch (_) {
        if (mounted) {
          setState(
            () => _recoveryErrorMessage = 'Could not reset saved passwords.',
          );
        }
      }
    }
    if (mounted) _maybeOpenFocusedModal();
  }

  Future<void> _confirmResetMachinesStore() async {
    final confirmed = await showHerdrConfirmModal(
      context: context,
      title: 'Reset Corrupted Store?',
      message: 'This permanently wipes the unreadable herdr_anywhere.v1.machines blob so you can add machines again. Pinned host keys are unaffected unless cleared separately.',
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
      message: 'This permanently wipes the unreadable herdr_anywhere.v1.known_hosts blob and disconnects active sessions. All hosts will require TOFU verification again on next connect.',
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

    final showReconnectAll = machines.isNotEmpty || machineLoad.isBlocked;
    final showEmpty = !machineLoad.isBlocked && machines.isEmpty;
    final viewportSize = MediaQuery.sizeOf(context);
    final isLandscape = viewportSize.width >= 600 && viewportSize.height < 500;

    final storageBanners = _buildStorageBanners(
      context,
      machineLoad: machineLoad,
      knownHostLoad: knownHostLoad,
    );

    final canOpenFeed =
        widget.onOpenFeed != null &&
        machines.isNotEmpty &&
        !machineLoad.isBlocked &&
        !connectionsBlocked &&
        !widget.controller.areAllConfiguredHostsBlockedByAuthStores;

    return HerdrScaffold(
      appBar: HerdrTopBar(
        compact: isLandscape,
        leading: [
          if (canOpenFeed)
            HerdrTopBarCellButton(
              label: '‹ FEED',
              compact: isLandscape,
              showRightBorder: true,
              semanticLabel: 'Return to live agent feed',
              onPressed: widget.onOpenFeed,
            ),
          HerdrTopBarCellButton(
            label: 'HOSTS (${machines.length})',
            active: true,
            compact: isLandscape,
          ),
        ],
        trailing: [
          if (showReconnectAll)
            HerdrTopBarCellButton(
              label: 'RECONNECT',
              semanticLabel: 'Reconnect All',
              compact: isLandscape,
              showRightBorder: true,
              onPressed: widget.controller.canReconnectAll
                  ? widget.controller.reconnectAll
                  : null,
            ),
          HerdrTopBarCellButton(
            label: 'KEYS',
            compact: isLandscape,
            showRightBorder: true,
            onPressed: () => Navigator.of(context).pushNamed('/keys'),
          ),
          HerdrTopBarCellButton(
            label: showEmpty ? '+ ADD HOST' : '+ ADD',
            tone: HerdrTone.accent,
            semanticLabel: 'Add Host',
            compact: isLandscape,
            onPressed: widget.controller.canAddMachine ? _openAddMachine : null,
          ),
        ],
      ),
      body: widget.controller.isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showEmpty)
                  HerdrTelemetryBar(
                    compact: isLandscape,
                    leading: const Text('TAILSCALE SSH │ PROTOCOL 22'),
                    trailing: const Text('KEYLESS'),
                  ),
                if (widget.controller.hasSessionSecrets)
                  HerdrTelemetryBar(
                    compact: isLandscape,
                    leading: const Text('SESSION SECRETS IN RAM'),
                    trailing: HerdrInlineCliButton(
                      label: 'CLEAR SESSION SECRETS',
                      onPressed: widget.controller.clearSessionSecrets,
                    ),
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_recoveryErrorMessage != null ||
                            storageBanners.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              HerdrSpacing.space12,
                              HerdrSpacing.space10,
                              HerdrSpacing.space12,
                              HerdrSpacing.space10,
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
                                          setState(
                                            () => _recoveryErrorMessage = null,
                                          );
                                        },
                                      ),
                                    ],
                                  ),
                                  if (storageBanners.isNotEmpty)
                                    const SizedBox(
                                      height: HerdrSpacing.space10,
                                    ),
                                ],
                                ...storageBanners,
                              ],
                            ),
                          ),
                        if (showEmpty)
                          Padding(
                            padding: const EdgeInsets.all(HerdrSpacing.space12),
                            child: _buildEmptyState(context),
                          )
                        else if (!machineLoad.isBlocked)
                          for (final machine in machines)
                            _buildMachineRow(
                              context,
                              machine: machine,
                              state: widget.controller.stateFor(machine.id),
                              connectionsBlocked: widget.controller
                                  .isConnectionBlocked(machine),
                            ),
                      ],
                    ),
                  ),
                ),
              ],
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
            message: '0 profiles could be decoded from secure storage. Adding machines and connecting are disabled until the unreadable store is reset.',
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
            message: 'iOS Keychain / Android Keystore could not be unlocked right now. Adding or connecting machines is paused until storage unlocks.',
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
            message: 'Connections are disabled (fail-closed) until the unreadable herdr_anywhere.v1.known_hosts store is reset.',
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
            message: 'Connections are paused (fail-closed) until secure storage unlocks.',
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

    switch (widget.controller.credentialLoad.status) {
      case AuthStoreStatus.quarantined:
        if (!widget.controller.credentialsErrorDismissed) {
          banners.add(
            HerdrBanner(
              tone: HerdrTone.warn,
              title: 'CREDENTIAL STORE WARNING (herdr_anywhere.v1.credentials)',
              message: 'Corrupt saved passwords were quarantined. Clear an affected password in Edit Profile or enter a replacement.',
              actions: [
                HerdrSecondaryButton(
                  label: 'Dismiss',
                  compact: true,
                  onPressed: widget.controller.dismissCredentialsError,
                ),
              ],
            ),
          );
        }
      case AuthStoreStatus.locked:
        banners.add(
          HerdrBanner(
            tone: HerdrTone.warn,
            title: 'SAVED PASSWORDS LOCKED (FAIL-CLOSED)',
            message: 'Unlock secure storage to use profiles that remember passwords. Other authentication methods remain available.',
            actions: [
              HerdrPrimaryButton(
                label: 'Retry Read',
                compact: true,
                onPressed: widget.controller.retryBlockedRead,
              ),
            ],
          ),
        );
      case AuthStoreStatus.corrupt:
        banners.add(
          HerdrBanner(
            tone: HerdrTone.danger,
            title: 'SAVED PASSWORDS CORRUPTED (FAIL-CLOSED)',
            message: 'Reset the unreadable credential store to reconnect profiles that remember passwords.',
            actions: [
              HerdrDangerButton(
                label: 'Reset Saved Passwords',
                compact: true,
                onPressed: _confirmResetCredentialsStore,
              ),
            ],
          ),
        );
      case AuthStoreStatus.ready:
        break;
    }

    if (banners.isEmpty) return const <Widget>[];
    return [
      for (var i = 0; i < banners.length; i++) ...[
        if (i > 0) const SizedBox(height: HerdrSpacing.space10),
        banners[i],
      ],
    ];
  }

  Widget _buildEmptyState(BuildContext context) {
    final tokens = context.herdrTheme;
    return HerdrCard(
      padding: const EdgeInsets.all(HerdrSpacing.space16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const HerdrChip(tone: HerdrTone.neutral, label: 'NO HOSTS'),
          const SizedBox(height: HerdrSpacing.space10),
          Text(
            'Connect a Herdr host',
            style: tokens.monoBody.copyWith(
              color: tokens.fg,
              fontSize: 14,
              height: 1.3,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: HerdrSpacing.space8),
          Text(
            'Add a machine reachable on your active Tailscale tailnet (tailscale up --ssh). No extra host daemon or SSH private keys needed.',
            style: TextStyle(color: tokens.muted, fontSize: 12.5, height: 1.45),
          ),
          const SizedBox(height: HerdrSpacing.space14),
          HerdrPrimaryButton(
            label: '+ ADD TAILSCALE HOST',
            expanded: true,
            onPressed: _openAddMachine,
          ),
        ],
      ),
    );
  }

  Widget _buildMachineRow(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required bool connectionsBlocked,
  }) {
    final hasSession =
        machine.sessionName != null && machine.sessionName!.isNotEmpty;
    final hasCustomSocket =
        machine.customSocketPath != null &&
        machine.customSocketPath!.isNotEmpty;
    final sessionMeta = hasSession ? ' │ sess:${machine.sessionName}' : '';
    final socketLabel = hasCustomSocket
        ? 'custom sock'
        : hasSession
        ? 'sess:${machine.sessionName}'
        : 'default sock';

    final HerdrTone rowTone;
    final HerdrChip statusChip;
    final String metaLine;
    final String? subtitleLine;
    final Widget primaryAction;

    switch (state.phase) {
      case ConnectionPhase.connected:
        rowTone = HerdrTone.ok;
        final rttMs = state.lastPingRtt?.inMilliseconds;
        statusChip = HerdrChip(
          tone: HerdrTone.ok,
          label: 'LIVE',
          value: rttMs != null ? '${rttMs}ms' : null,
        );
        metaLine =
            '${formatMachineTarget(machine)}$sessionMeta │ herdr ${state.serverVersion ?? '0.9.0'} • $socketLabel';
        subtitleLine = null;
        primaryAction = HerdrInlineCliButton(
          label: 'DIAG',
          semanticLabel: 'Diagnostics for ${machine.name}',
          onPressed: () => _openDiagnostics(machine),
        );
      case ConnectionPhase.disconnected:
        rowTone = HerdrTone.neutral;
        statusChip = const HerdrChip(tone: HerdrTone.neutral, label: 'OFF');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = state.diagnosticsNote == 'hostKeyRejected'
            ? 'Host key verification cancelled'
            : 'Disconnected';
        primaryAction = HerdrInlineCliButton(
          label: 'CONN',
          variant: HerdrInlineCliButtonVariant.accent,
          semanticLabel: 'Connect ${machine.name}',
          onPressed: connectionsBlocked
              ? null
              : () => widget.controller.connectInteractive(machine),
        );
      case ConnectionPhase.awaitingCredential:
        rowTone = HerdrTone.warn;
        statusChip = const HerdrChip(tone: HerdrTone.warn, label: 'CRED');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = 'SSH credentials required';
        primaryAction = HerdrInlineCliButton(
          label: 'UNLOCK',
          variant: HerdrInlineCliButtonVariant.accent,
          onPressed: connectionsBlocked
              ? null
              : () =>
                    _openSecurityModal(machine, openedFromMismatchError: false),
        );
      case ConnectionPhase.connecting:
        rowTone = HerdrTone.warn;
        statusChip = const HerdrChip(tone: HerdrTone.warn, label: 'CONN');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = formatSubStage(state.subStage);
        primaryAction = HerdrInlineCliButton(
          label: 'STOP',
          semanticLabel: 'Cancel connection to ${machine.name}',
          onPressed: () => widget.controller.disconnectMachine(machine.id),
        );
      case ConnectionPhase.reconnecting:
        rowTone = HerdrTone.warn;
        statusChip = HerdrChip(
          tone: HerdrTone.warn,
          label: 'RETRY',
          value: state.attempt > 0 ? '#${state.attempt}' : null,
        );
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine =
            '${redactAuthCheckUrls(state.error?.message ?? 'Transient failure')}${formatRetryCountdown(state.nextRetryAt, widget.controller.now())}';
        primaryAction = HerdrInlineCliButton(
          label: 'RETRY',
          variant: HerdrInlineCliButtonVariant.accent,
          semanticLabel: 'Retry connection to ${machine.name}',
          onPressed: connectionsBlocked
              ? null
              : () => widget.controller.retryInteractive(machine),
        );
      case ConnectionPhase.awaitingHostKey:
        final isMismatch = state.hostKeyChallenge?.isMismatch == true;
        rowTone = isMismatch ? HerdrTone.danger : HerdrTone.warn;
        statusChip = HerdrChip(
          tone: isMismatch ? HerdrTone.danger : HerdrTone.warn,
          label: isMismatch ? 'KEY' : 'TOFU',
        );
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = isMismatch
            ? 'Host key mismatch requires review'
            : 'Verify SSH host key (TOFU)';
        primaryAction = isMismatch
            ? HerdrInlineCliButton(
                label: 'KEY',
                variant: HerdrInlineCliButtonVariant.dangerOutline,
                semanticLabel: 'Inspect host key mismatch for ${machine.name}',
                onPressed: () =>
                    _openSecurityModal(machine, openedFromMismatchError: false),
              )
            : HerdrInlineCliButton(
                label: 'VERIFY',
                variant: HerdrInlineCliButtonVariant.accent,
                semanticLabel: 'Verify host key for ${machine.name}',
                onPressed: () =>
                    _openSecurityModal(machine, openedFromMismatchError: false),
              );
      case ConnectionPhase.awaitingAuthCheck:
        rowTone = HerdrTone.warn;
        statusChip = const HerdrChip(tone: HerdrTone.warn, label: 'AUTH');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = 'Tailscale SSH check approval required';
        primaryAction = HerdrInlineCliButton(
          label: 'VERIFY',
          variant: HerdrInlineCliButtonVariant.accent,
          semanticLabel: 'Verify Tailscale SSH check for ${machine.name}',
          onPressed: () =>
              _openSecurityModal(machine, openedFromMismatchError: false),
        );
      case ConnectionPhase.error:
        final isMismatch =
            state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch;
        rowTone = HerdrTone.danger;
        statusChip = const HerdrChip(tone: HerdrTone.danger, label: 'ERR');
        metaLine = isMismatch
            ? '${formatMachineTarget(machine)}$sessionMeta │ hostKeyMismatch'
            : '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = isMismatch
            ? 'Auto-retry paused — inspect key change'
            : redactAuthCheckUrls(state.error?.message ?? 'Connection error');
        primaryAction = isMismatch
            ? HerdrInlineCliButton(
                label: 'KEY',
                variant: HerdrInlineCliButtonVariant.dangerOutline,
                semanticLabel: 'Review host key mismatch for ${machine.name}',
                onPressed: () =>
                    _openSecurityModal(machine, openedFromMismatchError: true),
              )
            : HerdrInlineCliButton(
                label: 'RETRY',
                variant: HerdrInlineCliButtonVariant.accent,
                semanticLabel: 'Retry connection to ${machine.name}',
                onPressed: connectionsBlocked
                    ? null
                    : () => widget.controller.retryInteractive(
                        machine,
                        bypassStoredPassphrase: needsStoredPassphraseBypass(
                          state,
                        ),
                      ),
              );
    }

    final sessionState = widget.sessionStore?.stateFor(machine.id);
    var liveBlockedCount = 0;
    if (state.phase == ConnectionPhase.connected &&
        sessionState != null &&
        sessionState.syncPhase == SessionSyncPhase.live &&
        sessionState.freshness == SessionFreshness.live &&
        sessionState.snapshot != null) {
      for (final pane in sessionState.snapshot!.panes) {
        if (pane.agentStatus == AgentStatus.blocked) {
          liveBlockedCount++;
        }
      }
    }

    final statusLabel = statusPillForState(state).label;
    return HerdrCliRow(
      tone: rowTone,
      title: machine.name,
      leadingChips: [statusChip],
      trailingTitleChips: [
        HerdrChip(
          tone: HerdrTone.neutral,
          label: switch (machine.authMode) {
            AuthMode.tailscaleSsh => 'TS',
            AuthMode.password => 'PWD',
            AuthMode.privateKey => 'KEY',
          },
        ),
        if (liveBlockedCount > 0)
          HerdrChip(
            tone: HerdrTone.danger,
            label: 'BLK',
            value: '$liveBlockedCount',
          ),
      ],
      meta: metaLine,
      subtitle: subtitleLine,
      semanticLabel: [
        machine.name,
        statusLabel,
        if (liveBlockedCount > 0) '$liveBlockedCount blocked',
        metaLine,
        if (subtitleLine != null &&
            subtitleLine.isNotEmpty &&
            subtitleLine.toLowerCase() != statusLabel.toLowerCase())
          subtitleLine,
      ].join(', '),
      onTap: () => _onTapCard(machine, state),
      actions: [
        primaryAction,
        HerdrInlineCliButton(
          label: 'EDIT',
          semanticLabel: 'Edit ${machine.name}',
          onPressed: () => _openEditMachine(machine),
        ),
      ],
    );
  }
}
