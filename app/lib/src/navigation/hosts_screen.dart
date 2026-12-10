import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_presentation.dart';
import 'feed_sheets.dart';
import 'plugin_extension.dart';

class HostsScreen extends StatefulWidget {
  const HostsScreen({
    super.key,
    required this.sessionStore,
    required this.machineController,
    required this.pluginRegistry,
    required this.onOpenFeed,
    required this.onManageHosts,
    required this.onTriage,
  });

  final SessionStoreController sessionStore;
  final MachineShellController machineController;
  final PluginExtensionRegistry pluginRegistry;
  final ValueChanged<String?> onOpenFeed;
  final VoidCallback onManageHosts;
  final Future<void> Function(BuildContext, FeedHeaderBuilder) onTriage;

  @override
  State<HostsScreen> createState() => _HostsScreenState();
}

class _HostsScreenState extends State<HostsScreen> {
  bool _securityOpen = false;

  Future<void> _openHost(String id) async {
    final controller = widget.machineController;
    final machine = controller.machineById(id);
    if (machine == null) return;
    if (controller.isConnectionBlocked(machine)) {
      widget.onManageHosts();
      return;
    }
    final transport = controller.stateFor(id);
    if (!hasHostSecurityChallenge(transport)) {
      widget.onOpenFeed(id);
      return;
    }
    if (_securityOpen) return;
    _securityOpen = true;
    try {
      await showMachineSecurityModal(
        context: context,
        controller: controller,
        machine: machine,
        openedFromMismatchError: transport.phase == ConnectionPhase.error,
      );
    } finally {
      _securityOpen = false;
    }
  }

  PreferredSizeWidget _header(
    BuildContext context,
    FeedHeaderCell? open,
    ValueChanged<FeedHeaderCell> onCell,
  ) {
    final compact = isHerdrLandscape(context);
    final controller = widget.machineController;
    final store = widget.sessionStore;
    final groups = store.buildHostGroups(respectScopes: false);
    final live = groups
        .where(
          (group) => isHostLive(
            controller.stateFor(group.machine.id),
            group.sessionState,
          ),
        )
        .length;
    final title = 'HOSTS │ $live LIVE';
    return HerdrTopBar(
      compact: compact,
      title: compact ? HerdrPaneTitle(label: title) : HerdrBarTitle(title),
      trailing: [
        if (controller.isFeedAvailable)
          feedTriageCell(store, compact: compact, open: open, onCell: onCell),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FeedReactiveScope(
    sessionStore: widget.sessionStore,
    machineController: widget.machineController,
    builder: _buildPage,
  );

  Widget _buildPage(BuildContext context) {
    final controller = widget.machineController;
    final store = widget.sessionStore;
    final compact = isHerdrLandscape(context);
    final groups = store.buildHostGroups(respectScopes: false);
    final live = groups
        .where(
          (group) => isHostLive(
            controller.stateFor(group.machine.id),
            group.sessionState,
          ),
        )
        .toList();
    final workspaces = [for (final group in live) ...group.workspaces];
    final agents = [for (final workspace in workspaces) ...workspace.agents];
    final blocked = agents
        .where((entry) => entry.pane.agentStatus == AgentStatus.blocked)
        .length;
    final working = agents
        .where((entry) => entry.pane.agentStatus == AgentStatus.working)
        .length;
    final plugins = [
      for (final group in groups)
        for (final match in widget.pluginRegistry.resolveEnabled(
          group.sessionState.installedPlugins,
        ))
          (
            machine: group.machine,
            extension: match.extension,
            plugin: match.plugin,
          ),
    ];
    return FeedResyncShortcut(
      sessionStore: store,
      allHosts: true,
      child: HerdrScaffold(
        appBar: _header(
          context,
          null,
          (_) => widget.onTriage(context, _header),
        ),
        body: Column(
          children: [
            Expanded(
              child: feedRefreshable(
                sessionStore: store,
                hostScope: null,
                child: ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    if (controller.machines.length > 1)
                      HerdrCliRow(
                        tone: HerdrTone.neutral,
                        compact: compact,
                        leadingChips: const [
                          HerdrChip(tone: HerdrTone.accent, label: 'ALL'),
                        ],
                        title: 'All Live Hosts (${live.length})',
                        meta:
                            '$blocked blocked · $working working · ${workspaces.length} workspaces',
                        trailing: const HerdrRowChevron(),
                        onTap: () => widget.onOpenFeed(null),
                      ),
                    for (final group in groups)
                      _buildHostRow(
                        group: group,
                        transportState: controller.stateFor(group.machine.id),
                        connectionsBlocked: controller.isConnectionBlocked(
                          group.machine,
                        ),
                        compact: compact,
                        onTap: () => _openHost(group.machine.id),
                      ),
                    if (plugins.isNotEmpty)
                      HerdrSectionHeader(title: 'V2 PLUGINS', compact: compact),
                    for (final match in plugins)
                      HerdrCliRow(
                        tone: HerdrTone.neutral,
                        compact: compact,
                        title: match.extension.displayName,
                        subtitle: [
                          match.plugin.description,
                          'enabled',
                        ].nonNulls.join(' · '),
                        trailingTitleChips: [
                          HerdrChip(
                            tone: HerdrTone.neutral,
                            label: 'HOST',
                            value: match.machine.name,
                          ),
                          if (match.extension.badgeLabel case final badge?)
                            HerdrChip(tone: HerdrTone.accent, label: badge),
                        ],
                        onTap: () => match.extension.onOpen(
                          context,
                          machineId: match.machine.id,
                          plugin: match.plugin,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            HerdrFooterBar(
              compact: compact,
              actions: [
                HerdrSecondaryButton(
                  label: 'MANAGE HOSTS',
                  expanded: true,
                  onPressed: widget.onManageHosts,
                ),
                HerdrSecondaryButton(
                  label: 'SSH KEYS',
                  expanded: true,
                  onPressed: () => Navigator.of(context).pushNamed('/keys'),
                ),
                HerdrPrimaryButton(
                  label: '+ ADD HOST',
                  expanded: true,
                  onPressed: () =>
                      Navigator.of(context).pushNamed('/machines/new'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Widget _buildHostRow({
  required HostAgentGroup group,
  required MachineTransportState transportState,
  required VoidCallback onTap,
  required bool connectionsBlocked,
  required bool compact,
}) {
  final machine = group.machine;
  final sessionState = group.sessionState;

  Widget chevron(HerdrTone tone) =>
      HerdrRowChevron(accent: tone == HerdrTone.danger);

  // Blocked-store precedence before phase/freshness (`NAV.md` §4.2).
  if (connectionsBlocked) {
    return HerdrCliRow(
      tone: HerdrTone.danger,
      compact: compact,
      leadingChips: const [HerdrChip(tone: HerdrTone.danger, label: 'BLOCKED')],
      title: machine.name,
      meta: 'Blocked by secure storage — tap to open Hosts',
      trailing: chevron(HerdrTone.danger),
      onTap: onTap,
    );
  }

  final hasSecurity = hasHostSecurityChallenge(transportState);
  final isMismatch = isHostMismatchChallenge(transportState);

  if (hasSecurity) {
    final isAuthCheck =
        transportState.phase == ConnectionPhase.awaitingAuthCheck;
    final isCredential =
        transportState.phase == ConnectionPhase.awaitingCredential;
    final chipLabel = isCredential
        ? 'CRED'
        : (isAuthCheck ? 'AUTH' : (isMismatch ? 'KEY' : 'TOFU'));
    final tone = isMismatch ? HerdrTone.danger : HerdrTone.warn;
    final meta = isAuthCheck
        ? 'Tailscale check approval pending'
        : isMismatch
        ? 'Host key mismatch requires review'
        : isCredential
        ? 'SSH credentials required'
        : 'Verify SSH host key (TOFU)';
    return HerdrCliRow(
      tone: tone,
      compact: compact,
      leadingChips: [HerdrChip(tone: tone, label: chipLabel)],
      title: machine.name,
      meta: meta,
      trailing: chevron(tone),
      onTap: onTap,
    );
  }

  if (isHostLive(transportState, sessionState)) {
    var blocked = 0;
    var working = 0;
    for (final ws in group.workspaces) {
      for (final entry in ws.agents) {
        if (entry.pane.agentStatus == AgentStatus.blocked) {
          blocked++;
        } else if (entry.pane.agentStatus == AgentStatus.working) {
          working++;
        }
      }
    }
    return HerdrCliRow(
      tone: HerdrTone.ok,
      compact: compact,
      leadingChips: const [HerdrChip(tone: HerdrTone.ok, label: 'LIVE')],
      title: machine.name,
      meta:
          '$blocked blocked · $working working · ${group.workspaces.length} ws',
      trailing: chevron(HerdrTone.ok),
      onTap: onTap,
    );
  }

  final HerdrTone tone;
  final String chipLabel;
  final String meta;

  if (transportState.phase == ConnectionPhase.connected &&
      sessionState.syncPhase == SessionSyncPhase.syncing) {
    tone = HerdrTone.warn;
    chipLabel = 'SYNC';
    meta = 'Syncing live session snapshot…';
  } else if (transportState.phase == ConnectionPhase.connected &&
      sessionState.syncPhase == SessionSyncPhase.syncError) {
    tone = HerdrTone.danger;
    chipLabel = 'SYNC ERR';
    meta = 'Channel 2 open · awaiting Resync';
  } else if (sessionState.freshness == SessionFreshness.stale) {
    final pill = statusPillForState(transportState);
    tone = HerdrTone.warn;
    chipLabel = 'STALE';
    meta = 'Cached (${group.workspaces.length} ws) · ${pill.label}';
  } else if (transportState.phase == ConnectionPhase.connecting) {
    tone = HerdrTone.warn;
    chipLabel = 'CONN';
    meta = formatSubStage(transportState.subStage);
  } else if (transportState.phase == ConnectionPhase.reconnecting) {
    tone = HerdrTone.warn;
    chipLabel = 'RETRY';
    meta = redactAuthCheckUrls(
      transportState.error?.message ?? 'Reconnecting…',
    );
  } else if (transportState.phase == ConnectionPhase.error) {
    tone = HerdrTone.danger;
    chipLabel = 'ERR';
    meta = redactAuthCheckUrls(
      transportState.error?.message ?? 'Connection error',
    );
  } else {
    tone = HerdrTone.neutral;
    chipLabel = 'OFF';
    meta = 'Disconnected';
  }

  return HerdrCliRow(
    tone: tone,
    compact: compact,
    leadingChips: [HerdrChip(tone: tone, label: chipLabel)],
    title: machine.name,
    meta: meta,
    trailing: chevron(tone),
    onTap: onTap,
  );
}
