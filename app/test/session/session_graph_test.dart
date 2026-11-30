import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';

WorkspaceInfo _ws(
  String id, {
  int number = 1,
  String label = 'api',
  bool focused = false,
  int paneCount = 0,
  int tabCount = 0,
  String activeTabId = 'tab-1',
  AgentStatus agentStatus = AgentStatus.idle,
  WorkspaceWorktreeInfo? worktree,
}) {
  return WorkspaceInfo(
    workspaceId: id,
    number: number,
    label: label,
    focused: focused,
    paneCount: paneCount,
    tabCount: tabCount,
    activeTabId: activeTabId,
    agentStatus: agentStatus,
    worktree: worktree,
  );
}

TabInfo _tab(
  String id,
  String wsId, {
  int number = 1,
  String label = 'main',
  bool focused = false,
  int paneCount = 0,
  AgentStatus agentStatus = AgentStatus.idle,
}) {
  return TabInfo(
    tabId: id,
    workspaceId: wsId,
    number: number,
    label: label,
    focused: focused,
    paneCount: paneCount,
    agentStatus: agentStatus,
  );
}

PaneInfo _pane(
  String id,
  String wsId,
  String tabId, {
  bool focused = false,
  AgentStatus agentStatus = AgentStatus.idle,
  int revision = 1,
  String? agent,
  String? displayAgent,
  String? label,
  String? title,
  String? terminalTitleStripped,
  Map<String, String> stateLabels = const {},
  Map<String, String> tokens = const {},
  PaneScrollInfo? scroll,
}) {
  return PaneInfo(
    paneId: id,
    terminalId: 'term-$id',
    workspaceId: wsId,
    tabId: tabId,
    focused: focused,
    agentStatus: agentStatus,
    revision: revision,
    agent: agent,
    displayAgent: displayAgent,
    label: label,
    title: title,
    terminalTitleStripped: terminalTitleStripped,
    stateLabels: stateLabels,
    tokens: tokens,
    scroll: scroll,
  );
}

void main() {
  group('SessionGraph.applyEvent (all 26 EventKind variants + targeted)', () {
    test('handles workspace lifecycle events: created, updated, metadata_updated, renamed, focused, moved, reordered, closed', () {
      var graph = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1', number: 1, label: 'api', focused: true)],
          tabs: [_tab('t-1', 'ws-1', focused: true)],
          panes: [_pane('p-1', 'ws-1', 't-1', focused: true)],
          layouts: const [],
          agents: const [],
          focusedWorkspaceId: 'ws-1',
          focusedTabId: 't-1',
          focusedPaneId: 'p-1',
        ),
      );

      // workspace_created
      graph = graph.applyEvent(
        WorkspaceCreatedEvent(
          workspace: _ws('ws-2', number: 2, label: 'mob', activeTabId: 't-2'),
        ),
      );
      expect(graph.workspaces.map((w) => w.workspaceId), ['ws-1', 'ws-2']);

      // workspace_updated
      graph = graph.applyEvent(
        WorkspaceUpdatedEvent(
          workspace: _ws(
            'ws-2',
            number: 2,
            label: 'mobile',
            agentStatus: AgentStatus.working,
            activeTabId: 't-2',
          ),
        ),
      );
      expect(graph.workspaceById('ws-2')?.label, 'mobile');
      expect(graph.workspaceById('ws-2')?.agentStatus, AgentStatus.working);

      // workspace_metadata_updated
      graph = graph.applyEvent(
        WorkspaceMetadataUpdatedEvent(
          workspace: _ws(
            'ws-2',
            number: 2,
            label: 'mobile-v2',
            activeTabId: 't-2',
          ),
        ),
      );
      expect(graph.workspaceById('ws-2')?.label, 'mobile-v2');

      // workspace_renamed
      graph = graph.applyEvent(
        const WorkspaceRenamedEvent(workspaceId: 'ws-2', label: 'mob-renamed'),
      );
      expect(graph.workspaceById('ws-2')?.label, 'mob-renamed');

      // workspace_focused (updates focused flag & focusedWorkspaceId)
      graph = graph.applyEvent(
        TabCreatedEvent(tab: _tab('t-2', 'ws-2', focused: true)),
      );
      graph = graph.applyEvent(
        const WorkspaceFocusedEvent(workspaceId: 'ws-2'),
      );
      expect(graph.focusedWorkspaceId, 'ws-2');
      expect(graph.focusedTabId, 't-2');
      expect(graph.workspaceById('ws-1')?.focused, isFalse);
      expect(graph.workspaceById('ws-2')?.focused, isTrue);

      // workspace_moved (live uses authoritative list)
      graph = graph.applyEvent(
        WorkspaceMovedEvent(
          workspaceId: 'ws-2',
          insertIndex: 0,
          workspaces: [
            _ws('ws-2', number: 2, label: 'mob-renamed', focused: true),
            _ws('ws-1', number: 1, label: 'api'),
          ],
        ),
      );
      expect(graph.workspaces.map((w) => w.workspaceId), ['ws-2', 'ws-1']);

      // workspace_reordered (live uses authoritative list)
      graph = graph.applyEvent(
        WorkspaceReorderedEvent(
          workspaceIds: const ['ws-1', 'ws-2'],
          workspaces: [
            _ws('ws-1', number: 1, label: 'api'),
            _ws('ws-2', number: 2, label: 'mob-renamed', focused: true),
          ],
          beforeWorkspaceId: 'ws-2',
        ),
      );
      expect(graph.workspaces.map((w) => w.workspaceId), ['ws-1', 'ws-2']);

      // workspace_closed cascades tabs, panes, layouts, agents, focused*
      graph = graph.applyEvent(const WorkspaceClosedEvent(workspaceId: 'ws-1'));
      expect(graph.workspaces.map((w) => w.workspaceId), ['ws-2']);
      expect(graph.tabById('t-1'), isNull);
      expect(graph.paneById('p-1'), isNull);
    });

    test('handles worktree_created, worktree_opened, worktree_removed', () {
      var graph = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: const [],
          tabs: const [],
          panes: const [],
          layouts: const [],
          agents: const [],
        ),
      );

      const wt = WorktreeInfo(
        path: '/Users/alexis/repo-wt',
        isBare: false,
        isDetached: false,
        isPrunable: false,
        isLinkedWorktree: true,
        label: 'feat-nav',
        branch: 'feat/nav',
        openWorkspaceId: 'ws-wt',
      );
      final wsWt = _ws(
        'ws-wt',
        number: 1,
        label: 'nav',
        worktree: const WorkspaceWorktreeInfo(
          repoKey: 'repo-1',
          repoName: 'herdr-anywhere',
          repoRoot: '/Users/alexis/repo',
          checkoutPath: '/Users/alexis/repo-wt',
          isLinkedWorktree: true,
        ),
      );

      graph = graph.applyEvent(
        WorktreeCreatedEvent(workspace: wsWt, worktree: wt),
      );
      expect(graph.workspaceById('ws-wt'), isNotNull);
      expect(graph.worktreeBranchesByWorkspaceId['ws-wt'], 'feat/nav');

      graph = graph.applyEvent(
        WorktreeOpenedEvent(
          workspace: wsWt.copyWith(label: 'nav-open'),
          worktree: wt.copyWithBranch('feat/nav-2'),
          alreadyOpen: true,
        ),
      );
      expect(graph.workspaceById('ws-wt')?.label, 'nav-open');
      expect(graph.worktreeBranchesByWorkspaceId['ws-wt'], 'feat/nav-2');

      // worktree_removed with workspace == null cascades like workspace_closed
      graph = graph.applyEvent(
        const WorktreeRemovedEvent(
          workspaceId: 'ws-wt',
          worktree: wt,
          forced: false,
        ),
      );
      expect(graph.workspaceById('ws-wt'), isNull);
      expect(graph.worktreeBranchesByWorkspaceId.containsKey('ws-wt'), isFalse);
    });

    test(
      'handles tab_created, tab_renamed, tab_moved, tab_focused, tab_closed',
      () {
        var graph = SessionGraph.fromSnapshot(
          SessionSnapshot(
            version: '0.9.0',
            protocol: 22,
            workspaces: [_ws('ws-1', tabCount: 1, activeTabId: 't-1')],
            tabs: [_tab('t-1', 'ws-1', number: 1, label: 'one', focused: true)],
            panes: [_pane('p-1', 'ws-1', 't-1')],
            layouts: const [],
            agents: const [],
            focusedWorkspaceId: 'ws-1',
            focusedTabId: 't-1',
          ),
        );

        graph = graph.applyEvent(
          TabCreatedEvent(tab: _tab('t-2', 'ws-1', number: 2, label: 'two')),
        );
        expect(graph.workspaceById('ws-1')?.tabCount, 2);

        graph = graph.applyEvent(
          const TabRenamedEvent(
            tabId: 't-2',
            workspaceId: 'ws-1',
            label: 'two-r',
          ),
        );
        expect(graph.tabById('t-2')?.label, 'two-r');

        graph = graph.applyEvent(
          TabMovedEvent(
            tabId: 't-2',
            workspaceId: 'ws-1',
            insertIndex: 0,
            tabs: [
              _tab('t-2', 'ws-1', number: 2, label: 'two-r'),
              _tab('t-1', 'ws-1', number: 1, label: 'one', focused: true),
            ],
          ),
        );
        expect(graph.tabsForWorkspace('ws-1').map((t) => t.tabId), [
          't-2',
          't-1',
        ]);

        graph = graph.applyEvent(
          const TabFocusedEvent(tabId: 't-2', workspaceId: 'ws-1'),
        );
        expect(graph.focusedTabId, 't-2');
        expect(graph.workspaceById('ws-1')?.activeTabId, 't-2');
        expect(graph.tabById('t-2')?.focused, isTrue);
        expect(graph.tabById('t-1')?.focused, isFalse);

        graph = graph.applyEvent(
          const TabClosedEvent(tabId: 't-1', workspaceId: 'ws-1'),
        );
        expect(graph.tabById('t-1'), isNull);
        expect(graph.paneById('p-1'), isNull);
        expect(graph.workspaceById('ws-1')?.tabCount, 1);
        expect(graph.workspaceById('ws-1')?.paneCount, 0);
      },
    );

    test('handles pane_created agent synthesis, pane_updated, pane_output_changed, pane_exited, pane_focused, pane_closed', () {
      var graph = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1', tabCount: 1)],
          tabs: [_tab('t-1', 'ws-1', focused: true)],
          panes: const [],
          layouts: const [],
          agents: const [],
          focusedWorkspaceId: 'ws-1',
          focusedTabId: 't-1',
        ),
      );

      // pane_created does NOT synthesize AgentInfo (`NAV-P5` strict Agents vs Shells).
      graph = graph.applyEvent(
        PaneCreatedEvent(
          pane: _pane(
            'p-1',
            'ws-1',
            't-1',
            agent: 'claude',
            agentStatus: AgentStatus.working,
            revision: 1,
          ),
        ),
      );
      expect(graph.paneById('p-1'), isNotNull);
      expect(graph.agentForPane('p-1'), isNull);
      expect(graph.workspaceById('ws-1')?.agentStatus, AgentStatus.working);

      // pane_created with non-idle status & no agent string does NOT synthesize AgentInfo.
      graph = graph.applyEvent(
        PaneCreatedEvent(
          pane: _pane(
            'p-2',
            'ws-1',
            't-1',
            agentStatus: AgentStatus.blocked,
            revision: 1,
          ),
        ),
      );
      expect(graph.agentForPane('p-2'), isNull);
      expect(graph.workspaceById('ws-1')?.agentStatus, AgentStatus.blocked);

      // pane_updated on a non-agent pane updates pane metadata without promoting to AgentInfo.
      graph = graph.applyEvent(
        PaneUpdatedEvent(
          pane: _pane(
            'p-2',
            'ws-1',
            't-1',
            agentStatus: AgentStatus.done,
            revision: 2,
            title: 'Tests green',
          ),
        ),
      );
      expect(graph.paneById('p-2')?.title, 'Tests green');
      expect(graph.agentForPane('p-2'), isNull);

      // Explicit pane_agent_detected promotes p-1 into agents so subsequent updates maintain AgentInfo.
      graph = graph.applyEvent(
        const PaneAgentDetectedEvent(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          agent: 'claude',
          released: false,
        ),
      );
      expect(graph.agentForPane('p-1')?.agent, 'claude');

      // pane_output_changed updates revision monotonically
      graph = graph.applyEvent(
        const PaneOutputChangedEvent(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          revision: 7,
        ),
      );
      expect(graph.paneById('p-1')?.revision, 7);
      expect(graph.agentForPane('p-1')?.revision, 7);
      graph = graph.applyEvent(
        const PaneOutputChangedEvent(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          revision: 3,
        ),
      );
      expect(graph.paneById('p-1')?.revision, 7);

      // pane_exited keeps pane inspectable while marking exitedPaneIds
      graph = graph.applyEvent(
        const PaneExitedEvent(paneId: 'p-2', workspaceId: 'ws-1'),
      );
      expect(graph.exitedPaneIds, contains('p-2'));
      expect(graph.paneById('p-2'), isNotNull);

      // pane_focused
      graph = graph.applyEvent(
        const PaneFocusedEvent(paneId: 'p-2', workspaceId: 'ws-1'),
      );
      expect(graph.focusedPaneId, 'p-2');
      expect(graph.paneById('p-2')?.focused, isTrue);
      expect(graph.paneById('p-1')?.focused, isFalse);

      // pane_closed removes pane, agent, exitedPaneIds
      graph = graph.applyEvent(
        const PaneClosedEvent(paneId: 'p-2', workspaceId: 'ws-1'),
      );
      expect(graph.paneById('p-2'), isNull);
      expect(graph.agentForPane('p-2'), isNull);
      expect(graph.exitedPaneIds, isNot(contains('p-2')));
      expect(graph.workspaceById('ws-1')?.paneCount, 1);
    });

    test('handles pane_agent_detected (including released: true + finalStatus) and pane_agent_status_changed', () {
      var graph = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1', tabCount: 1, paneCount: 1)],
          tabs: [_tab('t-1', 'ws-1', paneCount: 1)],
          panes: [_pane('p-1', 'ws-1', 't-1')],
          layouts: const [],
          agents: const [],
        ),
      );

      graph = graph.applyEvent(
        const PaneAgentDetectedEvent(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          agent: 'codex',
        ),
      );
      expect(graph.paneById('p-1')?.agent, 'codex');
      expect(graph.agentForPane('p-1')?.agent, 'codex');

      graph = graph.applyEvent(
        PaneAgentStatusChangedEventData(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          agentStatus: AgentStatus.blocked,
          displayAgent: 'Codex CLI',
          title: 'Needs approval',
          stateLabels: const {'GATE': 'confirm'},
        ),
      );
      expect(graph.paneById('p-1')?.agentStatus, AgentStatus.blocked);
      expect(graph.agentForPane('p-1')?.displayAgent, 'Codex CLI');
      expect(graph.agentForPane('p-1')?.stateLabels, {'GATE': 'confirm'});
      expect(graph.workspaceById('ws-1')?.agentStatus, AgentStatus.blocked);

      // {} clears stateLabels
      graph = graph.applyEvent(
        PaneAgentStatusChangedEventData(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          agentStatus: AgentStatus.working,
          stateLabels: const {},
        ),
      );
      expect(graph.paneById('p-1')?.stateLabels, isEmpty);
      expect(graph.agentForPane('p-1')?.stateLabels, isEmpty);

      // released: true removes AgentInfo, assigns finalStatus, clears agent fields, recomputes workspace aggregate
      graph = graph.applyEvent(
        const PaneAgentDetectedEvent(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          released: true,
          finalStatus: AgentStatus.done,
        ),
      );
      expect(graph.agentForPane('p-1'), isNull);
      expect(graph.paneById('p-1')?.agent, isNull);
      expect(graph.paneById('p-1')?.displayAgent, isNull);
      expect(graph.paneById('p-1')?.agentStatus, AgentStatus.done);
      expect(graph.workspaceById('ws-1')?.agentStatus, AgentStatus.done);
    });

    test(
      'layout_updated reorders tab panes unconditionally by layout.panes',
      () {
        var graph = SessionGraph.fromSnapshot(
          SessionSnapshot(
            version: '0.9.0',
            protocol: 22,
            workspaces: [_ws('ws-1', tabCount: 1, paneCount: 3)],
            tabs: [_tab('t-1', 'ws-1', paneCount: 3)],
            panes: [
              _pane('p-1', 'ws-1', 't-1'),
              _pane('p-2', 'ws-1', 't-1'),
              _pane('p-3', 'ws-1', 't-1'),
            ],
            layouts: const [],
            agents: const [],
          ),
        );

        graph = graph.applyEvent(
          LayoutUpdatedEvent(
            layout: PaneLayoutSnapshot(
              workspaceId: 'ws-1',
              tabId: 't-1',
              zoomed: false,
              area: PaneLayoutRect(x: 0, y: 0, width: 120, height: 40),
              focusedPaneId: 'p-3',
              panes: [
                PaneLayoutPane(
                  paneId: 'p-3',
                  focused: true,
                  rect: PaneLayoutRect(x: 0, y: 0, width: 40, height: 40),
                ),
                PaneLayoutPane(
                  paneId: 'p-1',
                  focused: false,
                  rect: PaneLayoutRect(x: 40, y: 0, width: 40, height: 40),
                ),
                PaneLayoutPane(
                  paneId: 'p-2',
                  focused: false,
                  rect: PaneLayoutRect(x: 80, y: 0, width: 40, height: 40),
                ),
              ],
              splits: const [],
            ),
          ),
        );
        expect(graph.panesForTab('t-1').map((p) => p.paneId), [
          'p-3',
          'p-1',
          'p-2',
        ]);
      },
    );

    test('targeted events apply PaneAgentStatusChangedSubscriptionEvent and PaneScrollChangedEvent', () {
      var graph = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1', tabCount: 1, paneCount: 1)],
          tabs: [_tab('t-1', 'ws-1', paneCount: 1)],
          panes: [_pane('p-1', 'ws-1', 't-1', agent: 'claude')],
          layouts: const [],
          agents: [
            AgentInfo(
              terminalId: 'term-p-1',
              agentStatus: AgentStatus.idle,
              workspaceId: 'ws-1',
              tabId: 't-1',
              paneId: 'p-1',
              focused: true,
              revision: 1,
              agent: 'claude',
            ),
          ],
        ),
      );

      graph = graph.applyTargetedEvent(
        PaneAgentStatusChangedSubscriptionEvent(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          agentStatus: AgentStatus.blocked,
          title: 'Permission requested',
          stateLabels: const {'PROMPT': 'allow'},
        ),
      );
      expect(graph.paneById('p-1')?.agentStatus, AgentStatus.blocked);
      expect(graph.agentForPane('p-1')?.stateLabels, {'PROMPT': 'allow'});
      expect(graph.workspaceById('ws-1')?.agentStatus, AgentStatus.blocked);

      const scroll = PaneScrollInfo(
        offsetFromBottom: 12,
        maxOffsetFromBottom: 200,
        viewportRows: 40,
      );
      graph = graph.applyTargetedEvent(
        const PaneScrollChangedEvent(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          scroll: scroll,
        ),
      );
      expect(graph.paneById('p-1')?.scroll, scroll);
    });
  });

  group('Replay conflict rules (isBufferReplay / isReconcileReplay)', () {
    test('buffered pane_moved allows same-paneId unchanged-revision move and prevents newer snapshot downgrade', () {
      final base = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1', tabCount: 2, paneCount: 1)],
          tabs: [
            _tab('t-1', 'ws-1', number: 1, label: 'one', paneCount: 1),
            _tab('t-2', 'ws-1', number: 2, label: 'two', paneCount: 0),
          ],
          panes: [_pane('p-1', 'ws-1', 't-1', revision: 5, agent: 'claude')],
          layouts: const [],
          agents: [
            AgentInfo(
              terminalId: 'term-p-1',
              agentStatus: AgentStatus.working,
              workspaceId: 'ws-1',
              tabId: 't-1',
              paneId: 'p-1',
              focused: false,
              revision: 5,
              agent: 'claude',
              name: 'Claude Primary',
            ),
          ],
        ),
      );

      // Same-paneId unchanged-revision move to t-2 MUST apply during buffer replay.
      final moved = base.applyEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-1',
          previousTabId: 't-1',
          pane: _pane('p-1', 'ws-1', 't-2', revision: 5, agent: 'claude'),
          createdWorkspace: _ws('ws-1', tabCount: 99, label: 'stale-ws-label'),
          createdTab: _tab('t-2', 'ws-1', label: 'stale-tab-label'),
        ),
        isBufferReplay: true,
      );
      expect(moved.paneById('p-1')?.tabId, 't-2');
      expect(moved.agentForPane('p-1')?.tabId, 't-2');
      expect(moved.agentForPane('p-1')?.name, 'Claude Primary');
      // Must never overwrite existing workspace/tab metadata with buffered createdWorkspace/createdTab.
      expect(moved.workspaceById('ws-1')?.label, 'api');
      expect(moved.tabById('t-2')?.label, 'two');

      // Newer snapshot (revision 6 in t-3) must NOT be downgraded by stale buffered move (revision 5 in t-2).
      final newerSnapshot = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1', tabCount: 3, paneCount: 1)],
          tabs: [
            _tab('t-1', 'ws-1', number: 1),
            _tab('t-2', 'ws-1', number: 2),
            _tab('t-3', 'ws-1', number: 3, paneCount: 1),
          ],
          panes: [_pane('p-1', 'ws-1', 't-3', revision: 6)],
          layouts: const [],
          agents: const [],
        ),
      );
      final afterStaleReplay = newerSnapshot.applyEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-1',
          previousTabId: 't-1',
          pane: _pane('p-1', 'ws-1', 't-2', revision: 5),
        ),
        isBufferReplay: true,
      );
      expect(afterStaleReplay.paneById('p-1')?.tabId, 't-3');
      expect(afterStaleReplay.paneById('p-1')?.revision, 6);
    });

    test('replay workspace_moved, workspace_reordered, and tab_moved preserve snapshot metadata and skip on ID set divergence', () {
      final snapshotGraph = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [
            _ws(
              'ws-1',
              number: 1,
              label: 'fresh-api',
              agentStatus: AgentStatus.blocked,
            ),
            _ws(
              'ws-2',
              number: 2,
              label: 'fresh-mob',
              agentStatus: AgentStatus.working,
            ),
          ],
          tabs: [
            _tab('t-1', 'ws-1', number: 1, label: 'fresh-tab-1'),
            _tab('t-2', 'ws-1', number: 2, label: 'fresh-tab-2'),
          ],
          panes: const [],
          layouts: const [],
          agents: const [],
        ),
      );

      // Identical ID set reorders IDs only, preserving fresh labels/status!
      final reorderedWs = snapshotGraph.applyEvent(
        WorkspaceMovedEvent(
          workspaceId: 'ws-2',
          insertIndex: 0,
          workspaces: [
            _ws(
              'ws-2',
              number: 2,
              label: 'stale-mob',
              agentStatus: AgentStatus.idle,
            ),
            _ws(
              'ws-1',
              number: 1,
              label: 'stale-api',
              agentStatus: AgentStatus.idle,
            ),
          ],
        ),
        isBufferReplay: true,
      );
      expect(reorderedWs.workspaces.map((w) => w.workspaceId), [
        'ws-2',
        'ws-1',
      ]);
      expect(reorderedWs.workspaceById('ws-2')?.label, 'fresh-mob');
      expect(
        reorderedWs.workspaceById('ws-1')?.agentStatus,
        AgentStatus.blocked,
      );

      // Divergent ID set is skipped completely (avoids resurrecting closed workspace).
      final divergedWs = snapshotGraph.applyEvent(
        WorkspaceReorderedEvent(
          workspaceIds: const ['ws-2', 'ws-3'],
          workspaces: [
            _ws('ws-2', number: 2, label: 'stale-mob'),
            _ws('ws-3', number: 3, label: 'ghost'),
          ],
        ),
        isReconcileReplay: true,
      );
      expect(divergedWs.workspaces.map((w) => w.workspaceId), ['ws-1', 'ws-2']);

      // tab_moved during replay preserves fresh tab labels and skips on divergence.
      final reorderedTab = snapshotGraph.applyEvent(
        TabMovedEvent(
          tabId: 't-2',
          workspaceId: 'ws-1',
          insertIndex: 0,
          tabs: [
            _tab('t-2', 'ws-1', number: 2, label: 'stale-tab-2'),
            _tab('t-1', 'ws-1', number: 1, label: 'stale-tab-1'),
          ],
        ),
        isBufferReplay: true,
      );
      expect(reorderedTab.tabsForWorkspace('ws-1').map((t) => t.tabId), [
        't-2',
        't-1',
      ]);
      expect(reorderedTab.tabById('t-2')?.label, 'fresh-tab-2');
    });

    test('workspace_reordered replay uses workspaces IDs when workspaceIds is a subset, and absent replay closes are no-ops', () {
      final snapshotGraph = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [
            _ws(
              'ws-1',
              number: 1,
              label: 'fresh-1',
              agentStatus: AgentStatus.blocked,
              paneCount: 1,
              tabCount: 1,
              activeTabId: 't-1',
            ),
            _ws('ws-2', number: 2, label: 'fresh-2'),
            _ws('ws-3', number: 3, label: 'fresh-3'),
          ],
          tabs: [_tab('t-1', 'ws-1', focused: true, paneCount: 1)],
          panes: [
            _pane(
              'p-1',
              'ws-1',
              't-1',
              focused: true,
              agentStatus: AgentStatus.blocked,
            ),
          ],
          layouts: const [],
          agents: const [],
          focusedWorkspaceId: 'ws-1',
          focusedTabId: 't-1',
          focusedPaneId: 'p-1',
        ),
      );

      final reordered = snapshotGraph.applyEvent(
        WorkspaceReorderedEvent(
          workspaceIds: const ['ws-3'],
          workspaces: [
            _ws('ws-3', number: 3, label: 'stale-3'),
            _ws('ws-1', number: 1, label: 'stale-1'),
            _ws('ws-2', number: 2, label: 'stale-2'),
          ],
          beforeWorkspaceId: 'ws-1',
        ),
        isBufferReplay: true,
      );
      expect(reordered.workspaces.map((w) => w.workspaceId), [
        'ws-3',
        'ws-1',
        'ws-2',
      ]);
      expect(reordered.workspaceById('ws-1')?.label, 'fresh-1');

      final afterClosedTab = reordered.applyEvent(
        const TabClosedEvent(tabId: 't-absent', workspaceId: 'ws-1'),
        isBufferReplay: true,
      );
      expect(identical(afterClosedTab, reordered), isTrue);

      final afterClosedPane = reordered.applyEvent(
        const PaneClosedEvent(paneId: 'p-absent', workspaceId: 'ws-1'),
        isBufferReplay: true,
      );
      expect(identical(afterClosedPane, reordered), isTrue);

      final afterClosedWs = reordered.applyEvent(
        const WorkspaceClosedEvent(workspaceId: 'ws-absent'),
        isBufferReplay: true,
      );
      expect(identical(afterClosedWs, reordered), isTrue);

      const wt = WorktreeInfo(
        path: '/tmp/wt',
        isBare: false,
        isDetached: false,
        isPrunable: false,
        isLinkedWorktree: true,
        label: 'wt',
      );
      final afterWorktreeRemoved = reordered.applyEvent(
        const WorktreeRemovedEvent(
          workspaceId: 'ws-absent',
          worktree: wt,
          forced: false,
        ),
        isBufferReplay: true,
      );
      expect(identical(afterWorktreeRemoved, reordered), isTrue);
    });

    test('pane_moved orders occupied destination by layout, triggers orphan reconcile on missing layout or parent, updates activeTabId, and preserves AgentInfo.tokens', () {
      final layout = PaneLayoutSnapshot(
        workspaceId: 'ws-2',
        tabId: 't-dest',
        zoomed: false,
        area: PaneLayoutRect(x: 0, y: 0, width: 120, height: 40),
        focusedPaneId: 'p-moved',
        panes: [
          PaneLayoutPane(
            paneId: 'p-moved',
            focused: true,
            rect: PaneLayoutRect(x: 0, y: 0, width: 60, height: 40),
          ),
          PaneLayoutPane(
            paneId: 'p-existing',
            focused: false,
            rect: PaneLayoutRect(x: 60, y: 0, width: 60, height: 40),
          ),
        ],
        splits: const [],
      );

      final base = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [
            _ws(
              'ws-1',
              number: 1,
              tabCount: 2,
              paneCount: 1,
              activeTabId: 't-src',
            ),
            _ws(
              'ws-2',
              number: 2,
              tabCount: 1,
              paneCount: 1,
              activeTabId: 't-dest',
            ),
          ],
          tabs: [
            _tab('t-src', 'ws-1', number: 1, paneCount: 1),
            _tab('t-sibling', 'ws-1', number: 2, focused: false),
            _tab('t-dest', 'ws-2', number: 1, paneCount: 1),
          ],
          panes: [
            _pane(
              'p-1',
              'ws-1',
              't-src',
              agent: 'claude',
              tokens: const {'CI': 'pane-ci'},
            ),
            _pane('p-existing', 'ws-2', 't-dest'),
          ],
          layouts: [layout],
          agents: [
            AgentInfo(
              terminalId: 'term-p-1',
              agentStatus: AgentStatus.working,
              workspaceId: 'ws-1',
              tabId: 't-src',
              paneId: 'p-1',
              focused: false,
              revision: 1,
              agent: 'claude',
              tokens: const {'AGENT_ONLY': '1', 'CI': 'agent-ci'},
            ),
          ],
        ),
      );

      final movedWithLayout = base.reduceEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-1',
          previousTabId: 't-src',
          closedTabId: 't-src',
          pane: _pane(
            'p-moved',
            'ws-2',
            't-dest',
            agent: 'claude',
            tokens: const {'CI': 'pane-ci-new'},
          ),
        ),
      );
      expect(movedWithLayout.signals.needsOrphanReconcile, isFalse);
      expect(movedWithLayout.graph.panesForTab('t-dest').map((p) => p.paneId), [
        'p-moved',
        'p-existing',
      ]);
      expect(
        movedWithLayout.graph.workspaceById('ws-1')?.activeTabId,
        't-sibling',
      );
      expect(movedWithLayout.graph.agentForPane('p-moved')?.tokens, {
        'AGENT_ONLY': '1',
        'CI': 'agent-ci',
      });

      final updatedPane = movedWithLayout.graph.applyEvent(
        PaneUpdatedEvent(
          pane: _pane(
            'p-moved',
            'ws-2',
            't-dest',
            agent: 'claude',
            revision: 2,
            tokens: const {'CI': 'pane-ci-newer'},
          ),
        ),
      );
      expect(updatedPane.agentForPane('p-moved')?.tokens, {
        'AGENT_ONLY': '1',
        'CI': 'agent-ci',
      });

      final withoutLayout =
          SessionGraph.fromSnapshot(
            SessionSnapshot(
              version: '0.9.0',
              protocol: 22,
              workspaces: [_ws('ws-1', tabCount: 2, paneCount: 2)],
              tabs: [
                _tab('t-1', 'ws-1', number: 1, paneCount: 1),
                _tab('t-2', 'ws-1', number: 2, paneCount: 1),
              ],
              panes: [_pane('p-1', 'ws-1', 't-1'), _pane('p-2', 'ws-1', 't-2')],
              layouts: const [],
              agents: const [],
            ),
          ).reduceEvent(
            PaneMovedEvent(
              previousPaneId: 'p-1',
              previousWorkspaceId: 'ws-1',
              previousTabId: 't-1',
              pane: _pane('p-1', 'ws-1', 't-2'),
            ),
          );
      expect(withoutLayout.signals.needsOrphanReconcile, isTrue);

      final missingParent = base.reduceEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-1',
          previousTabId: 't-src',
          pane: _pane('p-orphan', 'ws-missing', 't-missing'),
        ),
      );
      expect(missingParent.signals.needsOrphanReconcile, isTrue);

      final metaOnly = base.reduceEvent(
        PaneAgentStatusChangedEventData(
          paneId: 'p-1',
          workspaceId: 'ws-1',
          agentStatus: AgentStatus.idle,
          title: 'Just title',
        ),
      );
      expect(metaOnly.signals.paneStatusChanged, isFalse);
    });

    test('close cascades orphaned children in both live and replay when parent record is absent, and is a no-op when no parent or children exist', () {
      final withOrphans = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1')],
          tabs: [_tab('t-1', 'ws-1'), _tab('t-orphan-ws', 'ws-missing')],
          panes: [
            _pane('p-in-orphan-ws', 'ws-missing', 't-orphan-ws'),
            _pane('p-in-missing-tab', 'ws-1', 't-missing'),
          ],
          layouts: const [],
          agents: [
            AgentInfo(
              terminalId: 'term-o1',
              agentStatus: AgentStatus.working,
              workspaceId: 'ws-missing',
              tabId: 't-orphan-ws',
              paneId: 'p-in-orphan-ws',
              focused: false,
              revision: 1,
            ),
            AgentInfo(
              terminalId: 'term-o2',
              agentStatus: AgentStatus.working,
              workspaceId: 'ws-1',
              tabId: 't-missing',
              paneId: 'p-in-missing-tab',
              focused: false,
              revision: 1,
            ),
          ],
        ),
      );

      // Absent workspace/tab with zero children is a strict no-op in both live and replay.
      final noopWs = withOrphans.reduceEvent(
        const WorkspaceClosedEvent(workspaceId: 'ws-none'),
        isBufferReplay: true,
      );
      expect(identical(noopWs.graph, withOrphans), isTrue);
      expect(noopWs.signals.removedPaneIds, isEmpty);

      final noopTab = withOrphans.reduceEvent(
        const TabClosedEvent(tabId: 't-none', workspaceId: 'ws-1'),
      );
      expect(identical(noopTab.graph, withOrphans), isTrue);
      expect(noopTab.signals.removedPaneIds, isEmpty);

      // Replay with matching orphaned children cascades them cleanly.
      final replayWs = withOrphans.reduceEvent(
        const WorkspaceClosedEvent(workspaceId: 'ws-missing'),
        isBufferReplay: true,
      );
      expect(replayWs.signals.closedWorkspaceIds, ['ws-missing']);
      expect(replayWs.signals.removedPaneIds, ['p-in-orphan-ws']);
      expect(replayWs.graph.tabById('t-orphan-ws'), isNull);
      expect(replayWs.graph.paneById('p-in-orphan-ws'), isNull);

      final replayTab = replayWs.graph.reduceEvent(
        const TabClosedEvent(tabId: 't-missing', workspaceId: 'ws-1'),
        isReconcileReplay: true,
      );
      expect(replayTab.signals.removedPaneIds, ['p-in-missing-tab']);
      expect(replayTab.graph.paneById('p-in-missing-tab'), isNull);

      // Live WorkspaceClosedEvent / TabClosedEvent also cascade orphaned children.
      final liveWs = withOrphans.reduceEvent(
        const WorkspaceClosedEvent(workspaceId: 'ws-missing'),
      );
      expect(liveWs.signals.closedWorkspaceIds, ['ws-missing']);
      expect(liveWs.signals.removedPaneIds, ['p-in-orphan-ws']);
      expect(liveWs.graph.tabById('t-orphan-ws'), isNull);
      expect(liveWs.graph.paneById('p-in-orphan-ws'), isNull);
      expect(liveWs.graph.agentForPane('p-in-orphan-ws'), isNull);

      final liveTab = withOrphans.reduceEvent(
        const TabClosedEvent(tabId: 't-missing', workspaceId: 'ws-1'),
      );
      expect(liveTab.signals.removedPaneIds, ['p-in-missing-tab']);
      expect(liveTab.graph.paneById('p-in-missing-tab'), isNull);
      expect(liveTab.graph.agentForPane('p-in-missing-tab'), isNull);
    });

    test('moving an exited pane preserves or re-keys exitedPaneIds marker', () {
      final start = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [_ws('ws-1'), _ws('ws-2', number: 2)],
          tabs: [_tab('t-1', 'ws-1'), _tab('t-2', 'ws-2')],
          panes: [_pane('p-1', 'ws-1', 't-1')],
          layouts: const [],
          agents: const [],
        ),
      ).applyEvent(const PaneExitedEvent(paneId: 'p-1', workspaceId: 'ws-1'));
      expect(start.exitedPaneIds, contains('p-1'));

      // Same-ID move preserves exited marker.
      final sameIdMoved = start.applyEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-1',
          previousTabId: 't-1',
          pane: _pane('p-1', 'ws-2', 't-2', revision: 2),
        ),
      );
      expect(sameIdMoved.exitedPaneIds, contains('p-1'));

      // ID-changing move re-keys exited marker to new paneId.
      final newIdMoved = sameIdMoved.applyEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-2',
          previousTabId: 't-2',
          pane: _pane('p-2', 'ws-1', 't-1', revision: 3),
        ),
      );
      expect(newIdMoved.exitedPaneIds, isNot(contains('p-1')));
      expect(newIdMoved.exitedPaneIds, contains('p-2'));
    });

    test('replaying pane_updated on obsolete move source followed by reflected pane_moved removes obsolete source without overwriting snapshot destination', () {
      final start = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [
            _ws('ws-1', tabCount: 2, paneCount: 1, activeTabId: 't-2'),
          ],
          tabs: [
            _tab('t-1', 'ws-1', number: 1, paneCount: 0, focused: false),
            _tab('t-2', 'ws-1', number: 2, paneCount: 1, focused: true),
          ],
          panes: [
            _pane(
              'p-2',
              'ws-1',
              't-2',
              agentStatus: AgentStatus.working,
              revision: 10,
              title: 'snapshot-dest',
            ),
          ],
          layouts: const [],
          agents: const [],
        ),
      );

      final resurrected = start.applyEvent(
        PaneUpdatedEvent(
          pane: _pane(
            'p-1',
            'ws-1',
            't-1',
            agentStatus: AgentStatus.blocked,
            revision: 2,
          ),
        ),
        isBufferReplay: true,
      );
      expect(resurrected.paneById('p-1'), isNotNull);

      final afterMove = resurrected.applyEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-1',
          previousTabId: 't-1',
          pane: _pane(
            'p-2',
            'ws-1',
            't-2',
            agentStatus: AgentStatus.working,
            revision: 10,
            title: 'older-move-payload',
          ),
        ),
        isBufferReplay: true,
      );
      expect(afterMove.paneById('p-1'), isNull);
      expect(afterMove.paneById('p-2')?.title, 'snapshot-dest');
      expect(afterMove.tabById('t-1')?.paneCount, 0);
      expect(afterMove.tabById('t-2')?.paneCount, 1);

      // Reflected move with closedTabId & closedWorkspaceId cascades replayed source tab & workspace
      final destOnly = SessionGraph.fromSnapshot(
        SessionSnapshot(
          version: '0.9.0',
          protocol: 22,
          workspaces: [
            _ws(
              'ws-dest',
              number: 2,
              tabCount: 1,
              paneCount: 1,
              activeTabId: 't-dest',
            ),
          ],
          tabs: [
            _tab('t-dest', 'ws-dest', number: 1, paneCount: 1, focused: true),
          ],
          panes: [
            _pane(
              'p-2',
              'ws-dest',
              't-dest',
              agentStatus: AgentStatus.working,
              revision: 10,
            ),
          ],
          layouts: const [],
          agents: const [],
        ),
      );
      final withRecreatedSource = destOnly
          .applyEvent(
            WorkspaceCreatedEvent(workspace: _ws('ws-src', number: 1)),
            isBufferReplay: true,
          )
          .applyEvent(
            TabCreatedEvent(tab: _tab('t-src', 'ws-src', number: 1)),
            isBufferReplay: true,
          )
          .applyEvent(
            PaneUpdatedEvent(pane: _pane('p-1', 'ws-src', 't-src')),
            isBufferReplay: true,
          );
      final afterReflectedClose = withRecreatedSource.applyEvent(
        PaneMovedEvent(
          previousPaneId: 'p-1',
          previousWorkspaceId: 'ws-src',
          previousTabId: 't-src',
          closedTabId: 't-src',
          closedWorkspaceId: 'ws-src',
          pane: _pane(
            'p-2',
            'ws-dest',
            't-dest',
            agentStatus: AgentStatus.working,
            revision: 10,
          ),
        ),
        isBufferReplay: true,
      );
      expect(afterReflectedClose.workspaceById('ws-src'), isNull);
      expect(afterReflectedClose.tabById('t-src'), isNull);
      expect(afterReflectedClose.paneById('p-1'), isNull);
      expect(afterReflectedClose.paneById('p-2'), isNotNull);
    });
  });
}

extension on WorktreeInfo {
  WorktreeInfo copyWithBranch(String? nextBranch) {
    return WorktreeInfo(
      path: path,
      isBare: isBare,
      isDetached: isDetached,
      isPrunable: isPrunable,
      isLinkedWorktree: isLinkedWorktree,
      label: label,
      branch: nextBranch,
      openWorkspaceId: openWorkspaceId,
    );
  }
}
