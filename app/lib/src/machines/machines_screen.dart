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

/// A cell of the `/machines` header the sheet over it keeps tappable.
enum MachinesHeaderCell { back, triage }

/// Draws the `/machines` header over `NAV-TRIAGE`: [triageOpen] joins the `!N`
/// tab to the sheet, every cell reports through [onCell] (the sheet pops first,
/// then the app acts).
typedef MachinesHeaderBuilder = PreferredSizeWidget Function(
  BuildContext context, {
  required bool triageOpen,
  required ValueChanged<MachinesHeaderCell> onCell,
});

/// Opens `NAV-TRIAGE` over `/machines` with this screen's own header as the
/// backdrop; the app root shows the sheet and owns what a pick in it does.
typedef MachinesTriageOpener = Future<void> Function(
  BuildContext context,
  MachinesHeaderBuilder headerBuilder,
);

/// Root Machine Management screen displaying configured hosts, storage health
/// banners, and quick connection controls.
class MachinesScreen extends StatefulWidget {
  const MachinesScreen({
    super.key,
    required this.controller,
    this.sessionStore,
    this.onOpenFeed,
    this.onOpenTriage,
    this.onOpenFeedForHost,
    this.onResetToMachines,
    @visibleForTesting this.clearSecretsOverride,
  });

  final MachineShellController controller;
  final SessionStoreController? sessionStore;
  final VoidCallback? onOpenFeed;

  /// Opens `NAV-TRIAGE` over `/machines` (the `!N` header cell, shown with the
  /// back cell only while the feed can open).
  final MachinesTriageOpener? onOpenTriage;
  final void Function(String machineId)? onOpenFeedForHost;
  final VoidCallback? onResetToMachines;

  /// Replaces `controller.clearSessionSecrets` (tests inject a failing or
  /// pending clear: the real one cannot be made to fail).
  final Future<void> Function()? clearSecretsOverride;

  @override
  State<MachinesScreen> createState() => _MachinesScreenState();
}

class _MachinesScreenState extends State<MachinesScreen> {
  String? _recoveryErrorMessage;
  bool _clearingSecrets = false;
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
  }

  Future<void> _openDiagnostics(MachineProfile machine) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: '/machines/${machine.id}/diagnostics'),
        builder: (_) => MachineDiagnosticsScreen(
          controller: widget.controller,
          machineId: machine.id,
          onOpenFeedForHost: widget.controller.onOpenConnectedMachine,
          onResetToMachines: widget.onResetToMachines,
        ),
      ),
    );
  }

  Future<void> _clearSecrets() async {
    if (_clearingSecrets) return;
    setState(() {
      _clearingSecrets = true;
      _recoveryErrorMessage = null;
    });
    try {
      await (widget.clearSecretsOverride ??
          widget.controller.clearSessionSecrets)();
    } catch (_) {
      if (mounted) {
        setState(
          () => _recoveryErrorMessage = 'Could not clear session secrets.',
        );
      }
    } finally {
      if (mounted) setState(() => _clearingSecrets = false);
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
  }

  Future<void> _confirmResetMachinesStore() async {
    final confirmed = await showHerdrConfirmModal(
      context: context,
      title: 'Reset Corrupted Store?',
      message: 'This permanently wipes the unreadable herdr_anywhere.v1.machines blob so you can add machines again. Pinned host keys are unaffected unless cleared separately.',
      confirmLabel: 'Reset Store',
    );
    if (!mounted || !confirmed) return;
    setState(() => _recoveryErrorMessage = null);
    try {
      await widget.controller.resetCorruptedMachines();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recoveryErrorMessage =
            'Failed to reset machines store: ${redactAuthCheckUrls('$e')}';
      });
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
    if (!mounted || !confirmed) return;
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
    }
  }

  Future<void> _confirmResetKnownHosts() async {
    final confirmed = await showHerdrConfirmModal(
      context: context,
      title: 'Reset Known Hosts?',
      message: 'This permanently wipes the unreadable herdr_anywhere.v1.known_hosts blob and disconnects active sessions. All hosts will require TOFU verification again on next connect.',
      confirmLabel: 'Reset Known Hosts',
    );
    if (!mounted || !confirmed) return;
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
    }
  }

  bool get _canOpenFeed =>
      widget.onOpenFeed != null &&
      widget.controller.machines.isNotEmpty &&
      !widget.controller.machineLoad.isBlocked &&
      !widget.controller.areAllConnectionsBlockedByKnownHosts &&
      !widget.controller.areAllConfiguredHostsBlockedByAuthStores;

  /// `back (canOpenFeed) · HOSTS (n) · !N (canOpenFeed)` (`NAV.md` §4.0); with
  /// [onCell] (the header drawn over `NAV-TRIAGE`) every cell reports there
  /// instead of acting, and [triageOpen] joins the `!N` tab to the sheet.
  PreferredSizeWidget _buildTopBar(
    BuildContext context, {
    required bool canOpenFeed,
    bool triageOpen = false,
    ValueChanged<MachinesHeaderCell>? onCell,
  }) {
    final isLandscape = isHerdrLandscape(context);
    final liveBlocked = widget.sessionStore?.liveBlockedCount ?? 0;
    return HerdrTopBar(
      compact: isLandscape,
      leading: [
        if (canOpenFeed)
          HerdrBackButton(
            compact: isLandscape,
            semanticLabel: 'Return to live agent feed',
            onPressed: onCell == null
                ? widget.onOpenFeed
                : () => onCell(MachinesHeaderCell.back),
          ),
      ],
      title: HerdrBarTitle('HOSTS (${widget.controller.machines.length})'),
      trailing: [
        if (canOpenFeed)
          HerdrPopoverButton(
            label: '!$liveBlocked',
            open: triageOpen,
            tone: liveBlocked > 0 ? HerdrTone.danger : null,
            compact: isLandscape,
            showRightBorder: false,
            semanticLabel: 'Blocked triage, $liveBlocked blocked',
            onPressed: onCell == null
                ? _openTriage
                : () => onCell(MachinesHeaderCell.triage),
          ),
      ],
    );
  }

  Future<void> _openTriage() async {
    final open = widget.onOpenTriage;
    if (open == null) return;
    await open(
      context,
      (ctx, {required triageOpen, required onCell}) => _buildTopBar(
        ctx,
        canOpenFeed: _canOpenFeed,
        triageOpen: triageOpen,
        onCell: onCell,
      ),
    );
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

    final secretCount = widget.controller.sessionSecretCount;
    final footerActions = <Widget>[
      if (secretCount > 0)
        HerdrSecondaryButton(
          label: 'CLEAR SECRETS ($secretCount)',
          expanded: true,
          onPressed: _clearingSecrets ? null : _clearSecrets,
        ),
      if (showReconnectAll)
        HerdrSecondaryButton(
          label: 'RECONNECT',
          expanded: true,
          onPressed: widget.controller.canReconnectAll
              ? widget.controller.reconnectAll
              : null,
        ),
      HerdrSecondaryButton(
        label: 'SSH KEYS',
        expanded: true,
        onPressed: () => Navigator.of(context).pushNamed('/keys'),
      ),
      HerdrPrimaryButton(
        label: '+ ADD HOST',
        expanded: true,
        onPressed: widget.controller.canAddMachine ? _openAddMachine : null,
      ),
    ];

    return HerdrScaffold(
      appBar: _buildTopBar(context, canOpenFeed: canOpenFeed),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: widget.controller.isLoading
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_recoveryErrorMessage != null)
                          HerdrBanner(
                            inset: 12,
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
                        ...storageBanners,
                        if (showEmpty)
                          Padding(
                            // The banners above carry the gutter themselves.
                            padding: EdgeInsets.fromLTRB(
                              HerdrSpacing.space12,
                              _recoveryErrorMessage != null ||
                                      storageBanners.isNotEmpty
                                  ? 0
                                  : HerdrSpacing.space12,
                              HerdrSpacing.space12,
                              HerdrSpacing.space12,
                            ),
                            child: _buildEmptyState(context),
                          )
                        else if (!machineLoad.isBlocked)
                          for (final machine in machines)
                            _buildMachineRow(
                              context,
                              machine: machine,
                              state: widget.controller.stateFor(machine.id),
                              isLandscape: isLandscape,
                            ),
                      ],
                    ),
                  ),
          ),
          HerdrFooterBar(compact: isLandscape, actions: footerActions),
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
            inset: 12,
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
            inset: 12,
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
              inset: 12,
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
            inset: 12,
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
            inset: 12,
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
              inset: 12,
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
              inset: 12,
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
            inset: 12,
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
            inset: 12,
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

    return banners;
  }

  Widget _buildEmptyState(BuildContext context) {
    final tokens = context.herdrTheme;
    return HerdrCard(
      padding: const EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space16,
        vertical: 18,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const HerdrChip(tone: HerdrTone.neutral, label: 'NO HOSTS'),
          const SizedBox(height: HerdrSpacing.space12),
          Text(
            'Connect a Herdr host',
            style: tokens.monoL.copyWith(
              color: tokens.fg,
              height: 1.3,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: HerdrSpacing.space12),
          Text(
            'Add a machine via Tailscale SSH (tailscale up --ssh), SSH password, or an SSH key.',
            style: tokens.textM.copyWith(color: tokens.muted, height: 1.45),
          ),
        ],
      ),
    );
  }

  Widget _buildMachineRow(
    BuildContext context, {
    required MachineProfile machine,
    required MachineTransportState state,
    required bool isLandscape,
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
      case ConnectionPhase.disconnected:
        rowTone = HerdrTone.neutral;
        statusChip = const HerdrChip(tone: HerdrTone.neutral, label: 'OFF');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = state.diagnosticsNote == 'hostKeyRejected'
            ? 'Host key verification cancelled'
            : 'Disconnected';
      case ConnectionPhase.awaitingCredential:
        rowTone = HerdrTone.warn;
        statusChip = const HerdrChip(tone: HerdrTone.warn, label: 'CRED');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = 'SSH credentials required';
      case ConnectionPhase.connecting:
        rowTone = HerdrTone.warn;
        statusChip = const HerdrChip(tone: HerdrTone.warn, label: 'CONN');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = formatSubStage(state.subStage);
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
      case ConnectionPhase.awaitingAuthCheck:
        rowTone = HerdrTone.warn;
        statusChip = const HerdrChip(tone: HerdrTone.warn, label: 'AUTH');
        metaLine = '${formatMachineTarget(machine)}$sessionMeta';
        subtitleLine = 'Tailscale SSH check approval required';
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
      compact: isLandscape,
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
      onTap: () => unawaited(_openDiagnostics(machine)),
      trailing: HerdrRowChevron(accent: rowTone == HerdrTone.danger),
    );
  }
}
