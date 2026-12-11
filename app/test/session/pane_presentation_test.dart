import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';

PaneInfo _pane({
  String paneId = 'p-1',
  String? displayAgent,
  String? agent,
  String? label,
  String? terminalTitleStripped,
  String? title,
  String? cwd,
  String? foregroundCwd,
  Map<String, String> stateLabels = const {},
  Map<String, String> tokens = const {},
}) {
  return PaneInfo(
    paneId: paneId,
    terminalId: 't-$paneId',
    workspaceId: 'ws-1',
    tabId: 'tab-1',
    focused: false,
    agentStatus: AgentStatus.working,
    revision: 1,
    displayAgent: displayAgent,
    agent: agent,
    label: label,
    terminalTitleStripped: terminalTitleStripped,
    title: title,
    cwd: cwd,
    foregroundCwd: foregroundCwd,
    stateLabels: stateLabels,
    tokens: tokens,
  );
}

void main() {
  group('PanePresentation', () {
    test('8-step displayName precedence fallback with TabInfo.label first verbatim', () {
      final pFull = _pane(
        paneId: '42',
        displayAgent: 'DisplayAgent',
        agent: 'claude',
        label: 'PaneLabel',
        terminalTitleStripped: 'TermStripped',
        title: 'RawTitle',
      );
      final agentNamed = AgentInfo(
        terminalId: 't-p-1',
        agentStatus: AgentStatus.working,
        workspaceId: 'ws-1',
        tabId: 'tab-1',
        paneId: '42',
        focused: false,
        revision: 1,
        name: 'AgentName',
      );
      const tabLabeled = TabInfo(
        tabId: 'tab-1',
        workspaceId: 'ws-1',
        number: 1,
        label: '  PR-14 review  ',
        focused: true,
        paneCount: 1,
        agentStatus: AgentStatus.working,
      );
      expect(
        PanePresentation.displayName(pFull, agentNamed, tabLabeled),
        '  PR-14 review  ',
      );
      expect(
        PanePresentation.displayName(
          pFull,
          agentNamed,
          tabLabeled.copyWith(label: ''),
        ),
        'AgentName',
      );
      expect(PanePresentation.displayName(pFull, agentNamed), 'AgentName');
      expect(
        PanePresentation.displayName(
          pFull,
          agentNamed.copyWith(name: () => '   '),
        ),
        'DisplayAgent',
      );
      expect(
        PanePresentation.displayName(
          _pane(
            paneId: '42',
            agent: 'claude',
            label: 'PaneLabel',
            terminalTitleStripped: 'TermStripped',
            title: 'RawTitle',
          ),
        ),
        'claude',
      );
      expect(
        PanePresentation.displayName(
          _pane(
            paneId: '42',
            label: 'PaneLabel',
            terminalTitleStripped: 'TermStripped',
            title: 'RawTitle',
          ),
        ),
        'PaneLabel',
      );
      expect(
        PanePresentation.displayName(
          _pane(
            paneId: '42',
            terminalTitleStripped: 'TermStripped',
            title: 'RawTitle',
          ),
        ),
        'TermStripped',
      );
      expect(
        PanePresentation.displayName(_pane(paneId: '42', title: 'RawTitle')),
        'RawTitle',
      );
      expect(PanePresentation.displayName(_pane(paneId: '42')), 'Pane 42');
    });

    test(
      'metadataTokens enforces precedence, ascending sort, and cap of 3',
      () {
        final pane = _pane(
          stateLabels: const {'PR': 'p-sl', 'GATE': 'p-sl', 'Z': 'p-sl'},
          tokens: const {'PR': 'p-tok', 'CI': 'ok', 'CONFIRM': 'tag'},
        );
        final agent = AgentInfo(
          terminalId: 't-p-1',
          agentStatus: AgentStatus.blocked,
          workspaceId: 'ws-1',
          tabId: 'tab-1',
          paneId: 'p-1',
          focused: false,
          revision: 1,
          stateLabels: const {'GATE': 'a-sl', 'PR': 'a-sl', 'ENV': 'prod'},
          tokens: const {'PR': '#42', 'A': 'top'},
        );

        final tokens = PanePresentation.metadataTokens(pane, agent);
        // Merged keys: A(top), CI(ok), CONFIRM(tag), ENV(prod), GATE(a-sl), PR(#42), Z(p-sl)
        // Sorted ascending & capped at 3: A, CI, CONFIRM.
        expect(tokens.map((t) => '${t.key}:${t.value}').toList(), [
          'A:top',
          'CI:ok',
          'CONFIRM:tag',
        ]);

        // Verify exact 4-tier override precedence on same key `PR`:
        final prOnly = PanePresentation.metadataTokens(
          _pane(stateLabels: const {'PR': '1'}, tokens: const {'PR': '3'}),
          agent.copyWith(
            stateLabels: const {'PR': '2'},
            tokens: const {'PR': '4'},
          ),
        );
        expect(prOnly.single.value, '4');

        final paneTokenBeatsAgentState = PanePresentation.metadataTokens(
          _pane(stateLabels: const {'PR': '1'}, tokens: const {'PR': '3'}),
          agent.copyWith(stateLabels: const {'PR': '2'}, tokens: const {}),
        );
        expect(paneTokenBeatsAgentState.single.value, '3');

        final agentStateBeatsPaneState = PanePresentation.metadataTokens(
          _pane(stateLabels: const {'PR': '1'}, tokens: const {}),
          agent.copyWith(stateLabels: const {'PR': '2'}, tokens: const {}),
        );
        expect(agentStateBeatsPaneState.single.value, '2');
      },
    );

    test('zero-RPC workspaceSubtitle, workspaceDetailRows, compactPath, and agentSubtitle', () {
      final wsPlain = WorkspaceInfo(
        workspaceId: 'ws-1',
        number: 1,
        label: 'api',
        focused: true,
        paneCount: 1,
        tabCount: 1,
        activeTabId: 't-1',
        agentStatus: AgentStatus.idle,
      );
      expect(PanePresentation.workspaceSubtitle(wsPlain), isNull);
      expect(
        PanePresentation.workspaceDetailRows(
          wsPlain,
          sessionName: null,
          agentCount: 1,
        ),
        [(label: 'Session', value: 'default · 1 agent · 0 shells')],
      );

      final wsLinked = WorkspaceInfo(
        workspaceId: 'ws-2',
        number: 2,
        label: 'mob',
        focused: false,
        paneCount: 2,
        tabCount: 1,
        activeTabId: 't-2',
        agentStatus: AgentStatus.working,
        worktree: const WorkspaceWorktreeInfo(
          repoKey: 'rk',
          repoName: 'herdr-anywhere',
          repoRoot: '/Users/alexis/workspace/herdr-anywhere',
          checkoutPath: '/Users/alexis/workspace/herdr-anywhere-nav',
          isLinkedWorktree: true,
        ),
      );
      expect(
        PanePresentation.workspaceSubtitle(wsLinked),
        'herdr-anywhere · worktree: herdr-anywhere-nav',
      );
      expect(
        PanePresentation.workspaceSubtitle(wsLinked, cachedBranch: 'feat/nav'),
        'herdr-anywhere · feat/nav · worktree: herdr-anywhere-nav',
      );
      expect(
        PanePresentation.workspaceDetailRows(
          wsLinked,
          sessionName: 'work',
          agentCount: 2,
          shellCount: 1,
          cachedBranch: 'feat/nav',
        ),
        [
          (label: 'Repo', value: 'herdr-anywhere (Linked worktree)'),
          (
            label: 'Checkout',
            value: '~/workspace/herdr-anywhere-nav (feat/nav)',
          ),
          (label: 'Session', value: 'work · 2 agents · 1 shell'),
        ],
      );

      final wsSubdir = wsLinked.copyWith(
        worktree: () => const WorkspaceWorktreeInfo(
          repoKey: 'rk',
          repoName: 'monorepo',
          repoRoot: '/home/dev/monorepo',
          checkoutPath: '/home/dev/monorepo/apps/mobile',
          isLinkedWorktree: false,
        ),
      );
      expect(PanePresentation.workspaceSubtitle(wsSubdir), 'monorepo · mobile');

      // Framed workspace header context & FEED-SCOPED-WS telemetry label (NAV-P6)
      final wsMain = wsLinked.copyWith(
        worktree: () => const WorkspaceWorktreeInfo(
          repoKey: 'rk',
          repoName: 'herdr',
          repoRoot: '/Users/alexis/workspace/herdr',
          checkoutPath: '/Users/alexis/workspace/herdr',
          isLinkedWorktree: false,
        ),
      );
      expect(PanePresentation.workspaceBranchOrCheckout(wsPlain), isNull);
      expect(
        PanePresentation.workspaceHeaderContext(
          wsPlain,
          allScope: true,
          hostShort: 'mbp-m3',
        ),
        'mbp-m3',
      );
      expect(
        PanePresentation.workspaceHeaderContext(
          wsPlain,
          allScope: false,
          hostShort: 'mbp-m3',
        ),
        isNull,
      );
      expect(PanePresentation.scopedWorkspaceTelemetryLabel(wsPlain), '#1 api');

      expect(
        PanePresentation.workspaceHeaderContext(
          wsMain,
          allScope: true,
          hostShort: 'mbp-m3',
        ),
        'mbp-m3 · herdr',
      );
      expect(
        PanePresentation.workspaceHeaderContext(
          wsMain,
          allScope: false,
          hostShort: 'mbp-m3',
        ),
        'herdr',
      );
      expect(
        PanePresentation.workspaceHeaderContext(
          wsMain,
          allScope: false,
          cachedBranch: 'main',
        ),
        'main',
      );
      expect(
        PanePresentation.scopedWorkspaceTelemetryLabel(wsMain),
        'herdr · main checkout',
      );
      expect(
        PanePresentation.scopedWorkspaceTelemetryLabel(
          wsMain,
          cachedBranch: 'main',
        ),
        'herdr · main checkout (main)',
      );
      expect(
        PanePresentation.scopedWorkspaceTelemetryLabel(wsSubdir),
        'monorepo · main checkout (mobile)',
      );
      expect(
        PanePresentation.workspaceHeaderContext(
          wsLinked,
          allScope: true,
          hostShort: 'mbp-m3',
        ),
        'mbp-m3 · herdr-anywhere-nav',
      );
      expect(
        PanePresentation.scopedWorkspaceTelemetryLabel(wsLinked),
        'herdr-anywhere · linked worktree (herdr-anywhere-nav)',
      );
      expect(
        PanePresentation.scopedWorkspaceTelemetryLabel(
          wsLinked,
          cachedBranch: 'feat/nav-p6',
        ),
        'herdr-anywhere · linked worktree (feat/nav-p6)',
      );

      expect(
        PanePresentation.compactPath('/Users/alexis/dev/app'),
        '~/dev/app',
      );
      expect(PanePresentation.compactPath('/home/alexis'), '~');
      expect(PanePresentation.compactPath('/var/log/herdr'), '/var/log/herdr');

      // agentSubtitle skips values equal to displayName
      expect(
        PanePresentation.agentSubtitle(
          _pane(
            agent: 'claude',
            terminalTitleStripped: 'claude',
            title: 'Running tests',
            foregroundCwd: '/Users/alexis/repo',
          ),
        ),
        'Running tests',
      );
      expect(
        PanePresentation.agentSubtitle(
          _pane(
            agent: 'claude',
            foregroundCwd: '/home/alexis/repo',
            cwd: '/home/alexis',
          ),
        ),
        '~/repo',
      );
    });

    test('metadataTokens enforces the 3-token NAV-P1 maximum cap', () {
      final pMany = _pane(
        tokens: const {'d': '4', 'b': '2', 'a': '1', 'c': '3'},
        stateLabels: const {'e': '5'},
      );
      final tokens = PanePresentation.metadataTokens(pMany, null, 10);
      expect(tokens.map((t) => '${t.key}:${t.value}').toList(), [
        'a:1',
        'b:2',
        'c:3',
      ]);
      expect(PanePresentation.metadataTokens(pMany, null, 0), isEmpty);
    });

    test('agentKind classifies strictly by agentInfo != null', () {
      final pClaude = _pane(agent: 'claude', displayAgent: 'codex');
      expect(PanePresentation.agentKind(null, pClaude), isNull);

      final agentBase = AgentInfo(
        terminalId: 't-1',
        agentStatus: AgentStatus.working,
        workspaceId: 'ws-1',
        tabId: 'tab-1',
        paneId: 'p-1',
        focused: false,
        revision: 1,
        agent: '  Claude ',
      );
      expect(PanePresentation.agentKind(agentBase, pClaude), AgentKind.claude);
      expect(
        PanePresentation.agentKind(
          agentBase.copyWith(agent: () => 'CODEX'),
          pClaude,
        ),
        AgentKind.codex,
      );
      expect(
        PanePresentation.agentKind(
          agentBase.copyWith(agent: () => 'Antigravity'),
          pClaude,
        ),
        AgentKind.agy,
      );
      expect(
        PanePresentation.agentKind(
          agentBase.copyWith(agent: () => 'AGY'),
          pClaude,
        ),
        AgentKind.agy,
      );
      expect(
        PanePresentation.agentKind(
          agentBase.copyWith(agent: () => null),
          _pane(),
        ),
        AgentKind.generic,
      );
    });
  });
}
