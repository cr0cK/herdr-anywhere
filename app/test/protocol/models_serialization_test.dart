import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';

void main() {
  final sampleWorkspaceJson = <String, dynamic>{
    'workspace_id': 'ws-1',
    'number': 1,
    'label': 'herdr-anywhere',
    'focused': true,
    'pane_count': 2,
    'tab_count': 1,
    'active_tab_id': 'tab-1',
    'agent_status': 'working',
    'tokens': {'pr_state': 'open', 'ci': 'passing'},
    'worktree': {
      'repo_key': 'repo-1',
      'repo_name': 'herdr-anywhere',
      'repo_root': '/home/dev/herdr-anywhere',
      'checkout_path': '/home/dev/herdr-anywhere/.worktrees/ssh',
      'is_linked_worktree': true,
    },
    'future_unknown_prop': 'ignored',
  };

  final sampleWorktreeJson = <String, dynamic>{
    'path': '/home/dev/herdr-anywhere/.worktrees/ssh',
    'is_bare': false,
    'is_detached': false,
    'is_prunable': false,
    'is_linked_worktree': true,
    'label': 'ssh',
    'branch': 'feat/ssh',
    'open_workspace_id': 'ws-1',
  };

  final sampleTabJson = <String, dynamic>{
    'tab_id': 'tab-1',
    'workspace_id': 'ws-1',
    'number': 1,
    'label': 'Main',
    'focused': true,
    'pane_count': 2,
    'agent_status': 'working',
  };

  final samplePaneJson = <String, dynamic>{
    'pane_id': 'pane-1',
    'terminal_id': 'term-1',
    'workspace_id': 'ws-1',
    'tab_id': 'tab-1',
    'focused': true,
    'agent_status': 'blocked',
    'revision': 42,
    'agent': 'claude',
    'display_agent': 'Claude Code',
    'agent_session': {
      'source': 'claude',
      'agent': 'claude',
      'kind': 'id',
      'value': 'sess-123',
    },
    'cwd': '/home/dev/herdr-anywhere',
    'foreground_cwd': '/home/dev/herdr-anywhere/app',
    'label': 'Agent',
    'title': 'Claude',
    'terminal_title': '\x1b]0;Claude\x07',
    'terminal_title_stripped': 'Claude',
    'scroll': {
      'offset_from_bottom': 0,
      'max_offset_from_bottom': 120,
      'viewport_rows': 40,
    },
    'state_labels': {'phase': 'approval'},
    'tokens': {'quota': '78%'},
    'unknown_future_field': 123,
  };

  final sampleLayoutJson = <String, dynamic>{
    'workspace_id': 'ws-1',
    'tab_id': 'tab-1',
    'zoomed': false,
    'area': {'x': 0, 'y': 0, 'width': 160, 'height': 48},
    'focused_pane_id': 'pane-1',
    'panes': [
      {
        'pane_id': 'pane-1',
        'focused': true,
        'rect': {'x': 0, 'y': 0, 'width': 80, 'height': 48},
      },
      {
        'pane_id': 'pane-2',
        'focused': false,
        'rect': {'x': 81, 'y': 0, 'width': 79, 'height': 48},
      },
    ],
    'splits': [
      {
        'id': 'split-1',
        'direction': 'right',
        'ratio': 0.5,
        'rect': {'x': 80, 'y': 0, 'width': 1, 'height': 48},
      },
    ],
  };

  final sampleAgentJson = <String, dynamic>{
    'terminal_id': 'term-1',
    'agent_status': 'blocked',
    'workspace_id': 'ws-1',
    'tab_id': 'tab-1',
    'pane_id': 'pane-1',
    'focused': true,
    'revision': 42,
    'agent': 'claude',
    'display_agent': 'Claude Code',
    'interactive_ready': true,
    'launch_pending': false,
    'screen_detection_skipped': false,
    'state_change_seq': 7,
    'name': 'Claude',
    'state_labels': {'wait': 'input'},
    'tokens': {'model': 'sonnet'},
  };

  group('Core Protocol 22 models', () {
    test('parses PingResult with capabilities and defaults', () {
      final full = PingResult.fromJson({
        'type': 'pong',
        'version': '0.9.0',
        'protocol': 22,
        'capabilities': {
          'live_handoff': true,
          'detached_server_daemon': true,
          'endpoint_protocol_generation': 3,
          'surface_interest': true,
          'health_check': true,
          'extra_cap': 'ignored',
        },
      });
      expect(full.capabilities?.liveHandoff, isTrue);
      expect(full.capabilities?.endpointProtocolGeneration, 3);
      expect(PingResult.fromJson(full.toJson()), full);

      final minimal = PingResult.fromJson({
        'type': 'pong',
        'version': '0.9.0',
        'protocol': 22,
        'capabilities': {'live_handoff': false},
      });
      expect(minimal.capabilities?.detachedServerDaemon, isFalse);
      expect(minimal.capabilities?.surfaceInterest, isFalse);
      expect(minimal.capabilities?.healthCheck, isFalse);

      // Explicit null on non-nullable defaulted boolean must be rejected.
      expect(
        () => ServerCapabilities.fromJson({
          'live_handoff': true,
          'health_check': null,
        }),
        throwsFormatException,
      );

      // uint32 bounds on protocol and endpoint_protocol_generation.
      expect(
        () => PingResult.fromJson({
          'type': 'pong',
          'version': '0.9.0',
          'protocol': 4294967296,
        }),
        throwsFormatException,
      );
      expect(
        () => ServerCapabilities.fromJson({
          'live_handoff': true,
          'endpoint_protocol_generation': 4294967296,
        }),
        throwsFormatException,
      );
    });

    test(
      'enforces uint16 bounds on PaneLayoutRect and token key/count limits',
      () {
        expect(
          () => PaneLayoutRect.fromJson({
            'x': 65536,
            'y': 0,
            'width': 80,
            'height': 24,
          }),
          throwsFormatException,
        );
        expect(
          () => PaneLayoutRect(x: 0, y: 0, width: 65536, height: 24),
          throwsFormatException,
        );

        final tooManyTokens = <String, String>{
          for (var i = 0; i < 33; i++) 'k$i': 'v',
        };
        expect(
          () => WorkspaceInfo.fromJson({
            ...sampleWorkspaceJson,
            'tokens': tooManyTokens,
          }),
          throwsFormatException,
        );
        expect(
          () => WorkspaceInfo.fromJson({
            ...sampleWorkspaceJson,
            'tokens': {'bad.key': '1'},
          }),
          throwsFormatException,
        );
        final baseSplitJson = {
          'id': 'split-1',
          'direction': 'right',
          'ratio': 0.5,
          'rect': {'x': 80, 'y': 0, 'width': 1, 'height': 48},
        };
        expect(PaneLayoutSplit.fromJson(baseSplitJson).ratio, 0.5);
        expect(
          () => PaneLayoutSplit.fromJson({
            ...baseSplitJson,
            'ratio': double.infinity,
          }),
          throwsFormatException,
        );
        expect(
          () => PaneLayoutSplit.fromJson({
            ...baseSplitJson,
            'ratio': double.negativeInfinity,
          }),
          throwsFormatException,
        );
        expect(
          () =>
              PaneLayoutSplit.fromJson({...baseSplitJson, 'ratio': double.nan}),
          throwsFormatException,
        );
      },
    );

    test('parses SessionSnapshot preserving tokens, nullable worktree, and unknown props', () {
      final wsWithoutWorktree = Map<String, dynamic>.from(sampleWorkspaceJson)
        ..remove('worktree')
        ..remove('tokens');
      final snapshotJson = {
        'type': 'session_snapshot',
        'snapshot': {
          'version': '0.9.0',
          'protocol': 22,
          'workspaces': [sampleWorkspaceJson, wsWithoutWorktree],
          'tabs': [sampleTabJson],
          'panes': [samplePaneJson],
          'layouts': [sampleLayoutJson],
          'agents': [sampleAgentJson],
          'focused_workspace_id': 'ws-1',
          'focused_tab_id': 'tab-1',
          'focused_pane_id': 'pane-1',
          'extra_snapshot_field': true,
        },
      };

      final snapshot = SessionSnapshot.fromResponseResult(snapshotJson);
      expect(snapshot.protocol, 22);
      expect(snapshot.workspaces.length, 2);
      expect(snapshot.workspaces[0].tokens, {
        'pr_state': 'open',
        'ci': 'passing',
      });
      expect(snapshot.workspaces[0].worktree?.isLinkedWorktree, isTrue);
      expect(snapshot.workspaces[1].tokens, isEmpty);
      expect(snapshot.workspaces[1].worktree, isNull);
      expect(snapshot.panes.single.scroll?.viewportRows, 40);
      expect(snapshot.panes.single.agentSession?.kind, AgentSessionRefKind.id);
      expect(
        snapshot.layouts.single.splits.single.direction,
        SplitDirection.right,
      );
      expect(snapshot.agents.single.stateChangeSeq, 7);
      expect(snapshot.agents.single.interactiveReady, isTrue);

      final rawJson = snapshot.toJson();
      expect(rawJson['focused_workspace_id'], 'ws-1');
      expect((rawJson['workspaces'] as List).first['workspace_id'], 'ws-1');
      expect(SessionSnapshot.fromJson(rawJson), snapshot);

      // Absent optional AgentInfo booleans remain null rather than false.
      final minimalAgent = AgentInfo.fromJson({
        'terminal_id': 'term-2',
        'agent_status': 'idle',
        'workspace_id': 'ws-1',
        'tab_id': 'tab-1',
        'pane_id': 'pane-2',
        'focused': false,
        'revision': 1,
      });
      expect(minimalAgent.interactiveReady, isNull);
      expect(minimalAgent.launchPending, isNull);
      expect(minimalAgent.screenDetectionSkipped, isNull);
      expect(minimalAgent.toJson().containsKey('interactive_ready'), isFalse);

      // Explicit null on optional non-nullable AgentInfo booleans is rejected.
      for (final key in [
        'interactive_ready',
        'launch_pending',
        'screen_detection_skipped',
      ]) {
        expect(
          () => AgentInfo.fromJson({
            'terminal_id': 'term-2',
            'agent_status': 'idle',
            'workspace_id': 'ws-1',
            'tab_id': 'tab-1',
            'pane_id': 'pane-2',
            'focused': false,
            'revision': 1,
            key: null,
          }),
          throwsFormatException,
          reason: '$key: null should be rejected',
        );
      }
    });

    test('parses PaneReadResult across ReadSource and ReadFormat', () {
      final result = PaneReadResult.fromResponseResult({
        'type': 'pane_read',
        'read': {
          'pane_id': 'pane-1',
          'workspace_id': 'ws-1',
          'tab_id': 'tab-1',
          'source': 'recent_unwrapped',
          'format': 'ansi',
          'text': 'hello\nworld',
          'revision': 99,
          'truncated': true,
        },
      });
      expect(result.source, ReadSource.recentUnwrapped);
      expect(result.format, ReadFormat.ansi);
      expect(result.truncated, isTrue);
      expect(PaneReadResult.fromJson(result.toJson()), result);
    });

    test('parses InstalledPluginInfo and PluginActionInfo', () {
      final plugin = InstalledPluginInfo.fromJson({
        'plugin_id': 'herdr-greenlight',
        'name': 'Greenlight',
        'version': '0.4.0',
        'manifest_path': '/plugins/greenlight/plugin.toml',
        'plugin_root': '/plugins/greenlight',
        'enabled': true,
        'source': {
          'kind': 'github',
          'owner': 'cr0cK',
          'repo': 'herdr-greenlight',
        },
        'platforms': ['linux', 'macos'],
        'actions': [
          {
            'id': 'refresh',
            'title': 'Refresh PRs',
            'command': ['greenlight', 'refresh'],
            'contexts': ['global', 'workspace'],
          },
        ],
        'panes': [
          {
            'id': 'dashboard',
            'title': 'Greenlight',
            'command': ['greenlight', 'ui'],
            'placement': 'popup',
            'width': '80%',
            'height': 30,
          },
        ],
      });
      expect(plugin.source.kind, PluginSourceKind.github);
      expect(plugin.panes.single.width, const PopupSizePercent('80%'));
      expect(plugin.panes.single.height, const PopupSizeCells(30));
      expect(InstalledPluginInfo.fromJson(plugin.toJson()), plugin);

      final action = PluginActionInfo.fromJson({
        'plugin_id': 'herdr-greenlight',
        'action_id': 'refresh',
        'title': 'Refresh PRs',
        'command': ['greenlight', 'refresh'],
        'contexts': ['workspace'],
        'platforms': ['linux'],
      });
      expect(PluginActionInfo.fromJson(action.toJson()), action);
    });
  });

  group('All 26 EventKind & 3 SubscriptionEventKind variants', () {
    test('round-trips every single EventKind variant from schema', () {
      final fixtures = <Map<String, dynamic>>[
        {
          'event': 'workspace_created',
          'data': {
            'type': 'workspace_created',
            'workspace': sampleWorkspaceJson,
          },
        },
        {
          'event': 'workspace_updated',
          'data': {
            'type': 'workspace_updated',
            'workspace': sampleWorkspaceJson,
          },
        },
        {
          'event': 'workspace_metadata_updated',
          'data': {
            'type': 'workspace_metadata_updated',
            'workspace': sampleWorkspaceJson,
          },
        },
        {
          'event': 'workspace_closed',
          'data': {
            'type': 'workspace_closed',
            'workspace_id': 'ws-1',
            'workspace': null,
          },
        },
        {
          'event': 'workspace_renamed',
          'data': {
            'type': 'workspace_renamed',
            'workspace_id': 'ws-1',
            'label': 'renamed',
          },
        },
        {
          'event': 'workspace_moved',
          'data': {
            'type': 'workspace_moved',
            'workspace_id': 'ws-1',
            'insert_index': 0,
            'workspaces': [sampleWorkspaceJson],
          },
        },
        {
          'event': 'workspace_reordered',
          'data': {
            'type': 'workspace_reordered',
            'workspace_ids': ['ws-1'],
            'workspaces': [sampleWorkspaceJson],
            'before_workspace_id': null,
          },
        },
        {
          'event': 'workspace_focused',
          'data': {'type': 'workspace_focused', 'workspace_id': 'ws-1'},
        },
        {
          'event': 'worktree_created',
          'data': {
            'type': 'worktree_created',
            'workspace': sampleWorkspaceJson,
            'worktree': sampleWorktreeJson,
          },
        },
        {
          'event': 'worktree_opened',
          'data': {
            'type': 'worktree_opened',
            'workspace': sampleWorkspaceJson,
            'worktree': sampleWorktreeJson,
            'already_open': true,
          },
        },
        {
          'event': 'worktree_removed',
          'data': {
            'type': 'worktree_removed',
            'workspace_id': 'ws-1',
            'worktree': sampleWorktreeJson,
            'forced': false,
          },
        },
        {
          'event': 'tab_created',
          'data': {'type': 'tab_created', 'tab': sampleTabJson},
        },
        {
          'event': 'tab_closed',
          'data': {
            'type': 'tab_closed',
            'tab_id': 'tab-1',
            'workspace_id': 'ws-1',
          },
        },
        {
          'event': 'tab_renamed',
          'data': {
            'type': 'tab_renamed',
            'tab_id': 'tab-1',
            'workspace_id': 'ws-1',
            'label': 'Tests',
          },
        },
        {
          'event': 'tab_moved',
          'data': {
            'type': 'tab_moved',
            'tab_id': 'tab-1',
            'workspace_id': 'ws-1',
            'insert_index': 1,
            'tabs': [sampleTabJson],
          },
        },
        {
          'event': 'tab_focused',
          'data': {
            'type': 'tab_focused',
            'tab_id': 'tab-1',
            'workspace_id': 'ws-1',
          },
        },
        {
          'event': 'pane_created',
          'data': {'type': 'pane_created', 'pane': samplePaneJson},
        },
        {
          'event': 'pane_closed',
          'data': {
            'type': 'pane_closed',
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
          },
        },
        {
          'event': 'pane_updated',
          'data': {'type': 'pane_updated', 'pane': samplePaneJson},
        },
        {
          'event': 'pane_focused',
          'data': {
            'type': 'pane_focused',
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
          },
        },
        {
          'event': 'pane_moved',
          'data': {
            'type': 'pane_moved',
            'previous_pane_id': 'pane-0',
            'previous_workspace_id': 'ws-0',
            'previous_tab_id': 'tab-0',
            'pane': samplePaneJson,
            'closed_tab_id': 'tab-0',
            'created_workspace': sampleWorkspaceJson,
          },
        },
        {
          'event': 'pane_output_changed',
          'data': {
            'type': 'pane_output_changed',
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
            'revision': 43,
          },
        },
        {
          'event': 'pane_exited',
          'data': {
            'type': 'pane_exited',
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
          },
        },
        {
          'event': 'pane_agent_detected',
          'data': {
            'type': 'pane_agent_detected',
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
            'agent': 'claude',
            'final_status': 'done',
            'released': false,
          },
        },
        {
          'event': 'pane_agent_status_changed',
          'data': {
            'type': 'pane_agent_status_changed',
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
            'agent_status': 'blocked',
            'agent': 'claude',
            'display_agent': 'Claude Code',
            'title': 'Approval needed',
            'state_labels': {'kind': 'tool'},
          },
        },
        {
          'event': 'layout_updated',
          'data': {'type': 'layout_updated', 'layout': sampleLayoutJson},
        },
      ];

      expect(fixtures.length, EventKind.values.length);
      final parsedKinds = <EventKind>{};
      for (final raw in fixtures) {
        final env = EventEnvelope.fromJson(raw);
        parsedKinds.add(env.event);
        final serialized = env.toJson();
        expect(serialized['event'], raw['event']);
        expect(EventEnvelope.fromJson(serialized), env);
      }
      expect(parsedKinds, EventKind.values.toSet());

      // Explicitly assert optional fields are preserved on decoded models and JSON.
      final movedEvent = EventEnvelope.fromJson(fixtures[20]);
      final movedData = movedEvent.data as PaneMovedEvent;
      expect(movedData.closedTabId, 'tab-0');
      expect(movedData.createdWorkspace?.workspaceId, 'ws-1');
      expect(movedData.createdTab, isNull);
      expect(movedData.closedWorkspaceId, isNull);

      final movedWithWorkspaceClose = EventEnvelope.fromJson({
        'event': 'pane_moved',
        'data': {
          'type': 'pane_moved',
          'previous_pane_id': 'pane-0',
          'previous_workspace_id': 'ws-0',
          'previous_tab_id': 'tab-0',
          'pane': samplePaneJson,
          'closed_workspace_id': 'ws-0',
          'created_tab': sampleTabJson,
        },
      });
      final movedWithWsData = movedWithWorkspaceClose.data as PaneMovedEvent;
      expect(movedWithWsData.closedWorkspaceId, 'ws-0');
      expect(movedWithWsData.createdTab?.tabId, 'tab-1');
      final movedWithWsJson = movedWithWorkspaceClose.toJson();
      expect(
        (movedWithWsJson['data']
            as Map<String, dynamic>)['closed_workspace_id'],
        'ws-0',
      );
      expect(
        ((movedWithWsJson['data'] as Map<String, dynamic>)['created_tab']
            as Map<String, dynamic>)['tab_id'],
        'tab-1',
      );
      expect(EventEnvelope.fromJson(movedWithWsJson), movedWithWorkspaceClose);

      final detectedEvent = EventEnvelope.fromJson(fixtures[23]);
      final detectedData = detectedEvent.data as PaneAgentDetectedEvent;
      expect(detectedData.agent, 'claude');
      expect(detectedData.finalStatus, AgentStatus.done);
      expect(detectedData.released, isFalse);

      final omittedReleased = EventEnvelope.fromJson({
        'event': 'pane_agent_detected',
        'data': {
          'type': 'pane_agent_detected',
          'pane_id': 'pane-1',
          'workspace_id': 'ws-1',
        },
      });
      expect((omittedReleased.data as PaneAgentDetectedEvent).released, isNull);
      expect(
        (omittedReleased.toJson()['data'] as Map<String, dynamic>).containsKey(
          'released',
        ),
        isFalse,
      );

      final statusEvent = EventEnvelope.fromJson(fixtures[24]);
      final statusData = statusEvent.data as PaneAgentStatusChangedEventData;
      expect(statusData.agent, 'claude');
      expect(statusData.displayAgent, 'Claude Code');
      expect(statusData.title, 'Approval needed');
      expect(statusData.stateLabels, {'kind': 'tool'});
      expect(
        (statusEvent.toJson()['data'] as Map<String, dynamic>)['state_labels'],
        {'kind': 'tool'},
      );
    });

    test('round-trips all 3 SubscriptionEventKind variants', () {
      final subFixtures = <Map<String, dynamic>>[
        {
          'event': 'pane.output_matched',
          'data': {
            'pane_id': 'pane-1',
            'matched_line': 'PASS',
            'read': {
              'pane_id': 'pane-1',
              'workspace_id': 'ws-1',
              'tab_id': 'tab-1',
              'source': 'recent_unwrapped',
              'format': 'text',
              'text': 'PASS\n',
              'revision': 50,
              'truncated': false,
            },
          },
        },
        {
          'event': 'pane.agent_status_changed',
          'data': {
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
            'agent_status': 'done',
            'agent': 'codex',
            'display_agent': 'Codex',
            'title': 'Finished',
            'state_labels': {'exit': '0'},
          },
        },
        {
          'event': 'pane.scroll_changed',
          'data': {
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
            'scroll': {
              'offset_from_bottom': 12,
              'max_offset_from_bottom': 120,
              'viewport_rows': 40,
            },
          },
        },
      ];

      final kinds = <SubscriptionEventKind>{};
      for (final raw in subFixtures) {
        final env = SubscriptionEventEnvelope.fromJson(raw);
        kinds.add(env.event);
        final serialized = env.toJson();
        expect(serialized['event'], raw['event']);
        expect(SubscriptionEventEnvelope.fromJson(serialized), env);
      }
      expect(kinds, SubscriptionEventKind.values.toSet());

      final subStatus = SubscriptionEventEnvelope.fromJson(subFixtures[1]);
      final subStatusData =
          subStatus.data as PaneAgentStatusChangedSubscriptionEvent;
      expect(subStatusData.agent, 'codex');
      expect(subStatusData.displayAgent, 'Codex');
      expect(subStatusData.title, 'Finished');
      expect(subStatusData.stateLabels, {'exit': '0'});
      expect(
        (subStatus.toJson()['data'] as Map<String, dynamic>)['state_labels'],
        {'exit': '0'},
      );
    });

    test('matches EventKind, SubscriptionEventKind, and Subscription types against captured schema', () {
      final schemaDoc = jsonDecode(
        File('../docs/protocol/herdr-protocol-22.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final schemas = schemaDoc['schemas'] as Map<String, dynamic>;

      final eventKindEnum = List<String>.from(
        (((schemas['event'] as Map)['\$defs'] as Map)['EventKind']
                as Map)['enum']
            as List,
      ).toSet();
      expect(EventKind.values.map((e) => e.wireValue).toSet(), eventKindEnum);

      final subEventKindEnum = List<String>.from(
        (((schemas['subscription_event'] as Map)['\$defs']
                    as Map)['SubscriptionEventKind']
                as Map)['enum']
            as List,
      ).toSet();
      expect(
        SubscriptionEventKind.values.map((e) => e.wireValue).toSet(),
        subEventKindEnum,
      );

      final subscriptionVariants =
          (((schemas['request'] as Map)['\$defs'] as Map)['Subscription']
                  as Map)['oneOf']
              as List;
      final schemaSubTypes = subscriptionVariants
          .map(
            (v) => ((v as Map)['properties'] as Map)['type']['const'] as String,
          )
          .toSet();
      final modelSubTypes = {
        ...GlobalSubscriptionType.values.map((e) => e.wireValue),
        'pane.output_matched',
        'pane.agent_status_changed',
        'pane.scroll_changed',
      };
      expect(modelSubTypes, schemaSubTypes);

      // Validate serialized model outputs against JSON Schema required fields,
      // property types, enums, and const discriminators in herdr-protocol-22.json.
      final validator = _MiniJsonSchemaValidator(schemaDoc);
      final ping = PingResult.fromJson({
        'type': 'pong',
        'version': '0.9.0',
        'protocol': 22,
        'capabilities': {'live_handoff': true},
      });
      validator.assertValid(ping.toJson(), {
        '\$ref': '#/schemas/success_response/\$defs/ResponseResult',
      });
      validator.assertValid(
        {
          'type': 'session_snapshot',
          'snapshot': SessionSnapshot.fromJson({
            'version': '0.9.0',
            'protocol': 22,
            'workspaces': [sampleWorkspaceJson],
            'tabs': [sampleTabJson],
            'panes': [samplePaneJson],
            'layouts': [sampleLayoutJson],
            'agents': [sampleAgentJson],
          }).toJson(),
        },
        {'\$ref': '#/schemas/success_response/\$defs/ResponseResult'},
      );
      validator.assertValid(
        {
          'type': 'pane_read',
          'read': PaneReadResult.fromResponseResult({
            'type': 'pane_read',
            'read': {
              'pane_id': 'pane-1',
              'workspace_id': 'ws-1',
              'tab_id': 'tab-1',
              'source': 'visible',
              'format': 'ansi',
              'text': 'hi',
              'revision': 1,
              'truncated': false,
            },
          }).toJson(),
        },
        {'\$ref': '#/schemas/success_response/\$defs/ResponseResult'},
      );
      validator.assertValid(
        InstalledPluginInfo.fromJson({
          'plugin_id': 'herdr-greenlight',
          'name': 'Greenlight',
          'version': '0.4.0',
          'manifest_path': '/p/plugin.toml',
          'plugin_root': '/p',
          'enabled': true,
        }).toJson(),
        {'\$ref': '#/schemas/success_response/\$defs/InstalledPluginInfo'},
      );
      validator.assertValid(
        PluginActionInfo.fromJson({
          'plugin_id': 'herdr-greenlight',
          'action_id': 'refresh',
          'title': 'Refresh',
          'command': ['greenlight', 'refresh'],
        }).toJson(),
        {'\$ref': '#/schemas/success_response/\$defs/PluginActionInfo'},
      );
      validator.assertValid(
        EventEnvelope.fromJson({
          'event': 'workspace_created',
          'data': {
            'type': 'workspace_created',
            'workspace': sampleWorkspaceJson,
          },
        }).toJson(),
        schemas['event'] as Map<String, dynamic>,
      );
      validator.assertValid(
        SubscriptionEventEnvelope.fromJson({
          'event': 'pane.scroll_changed',
          'data': {
            'pane_id': 'pane-1',
            'workspace_id': 'ws-1',
            'scroll': {
              'offset_from_bottom': 0,
              'max_offset_from_bottom': 10,
              'viewport_rows': 24,
            },
          },
        }).toJson(),
        schemas['subscription_event'] as Map<String, dynamic>,
      );

      final workspaceSchema = <String, dynamic>{
        r'$ref': r'#/schemas/success_response/$defs/WorkspaceInfo',
      };
      expect(
        validator.isValid({
          ...sampleWorkspaceJson,
          'tokens': {'bad key': '1'},
        }, workspaceSchema),
        isFalse,
      );
      expect(
        validator.isValid({
          ...sampleWorkspaceJson,
          'tokens': {for (var i = 0; i < 33; i++) 'k$i': 'v'},
        }, workspaceSchema),
        isFalse,
      );
    });
  });
}

final class _MiniJsonSchemaValidator {
  _MiniJsonSchemaValidator(this._root);

  final Map<String, dynamic> _root;

  Map<String, dynamic> _resolveRef(String ref) {
    final parts = ref.substring(2).split('/');
    dynamic cur = _root;
    for (final p in parts) {
      cur = (cur as Map<String, dynamic>)[p];
    }
    return cur as Map<String, dynamic>;
  }

  bool _matches(Object? value, Map<String, dynamic> schema) {
    if (schema.containsKey(r'$ref')) {
      return _matches(value, _resolveRef(schema[r'$ref'] as String));
    }
    if (schema.containsKey('oneOf')) {
      final options = schema['oneOf'] as List;
      return options
              .where((s) => _matches(value, s as Map<String, dynamic>))
              .length ==
          1;
    }
    if (schema.containsKey('anyOf')) {
      final options = schema['anyOf'] as List;
      return options.any((s) => _matches(value, s as Map<String, dynamic>));
    }
    if (schema.containsKey('const') && value != schema['const']) return false;
    if (schema.containsKey('enum') &&
        !(schema['enum'] as List).contains(value)) {
      return false;
    }
    final type = schema['type'];
    if (type is List) {
      if (!type.any((t) => _matchesType(value, t as String))) return false;
    } else if (type is String) {
      if (!_matchesType(value, type)) return false;
    }
    if (value is num) {
      final min = schema['minimum'] as num?;
      final max = schema['maximum'] as num?;
      if (min != null && value < min) return false;
      if (max != null && value > max) return false;
    }
    if (value is Map<String, dynamic>) {
      final req = schema['required'] as List?;
      if (req != null) {
        for (final r in req) {
          if (!value.containsKey(r)) return false;
        }
      }
      final props = schema['properties'] as Map<String, dynamic>?;
      if (props != null) {
        for (final entry in value.entries) {
          final propSchema = props[entry.key];
          if (propSchema is Map<String, dynamic> &&
              !_matches(entry.value, propSchema)) {
            return false;
          }
        }
      }
      final maxProperties = schema['maxProperties'] as int?;
      if (maxProperties != null && value.length > maxProperties) return false;
      final propNames = schema['propertyNames'] as Map<String, dynamic>?;
      final keyPattern = propNames?['pattern'] as String?;
      if (keyPattern != null) {
        final regex = RegExp(keyPattern);
        for (final key in value.keys) {
          if (!regex.hasMatch(key)) return false;
        }
      }
      final addProps = schema['additionalProperties'];
      if (addProps is Map<String, dynamic>) {
        for (final v in value.values) {
          if (!_matches(v, addProps)) return false;
        }
      }
    }
    if (value is List && schema.containsKey('items')) {
      final itemSchema = schema['items'] as Map<String, dynamic>;
      for (final item in value) {
        if (!_matches(item, itemSchema)) return false;
      }
    }
    return true;
  }

  bool _matchesType(Object? value, String type) => switch (type) {
    'null' => value == null,
    'boolean' => value is bool,
    'integer' => value is int,
    'number' => value is num,
    'string' => value is String,
    'array' => value is List,
    'object' => value is Map<String, dynamic>,
    _ => true,
  };

  bool isValid(Object? value, Map<String, dynamic> schema) =>
      _matches(value, schema);

  void assertValid(Object? value, Map<String, dynamic> schema) {
    expect(_matches(value, schema), isTrue, reason: 'Failed schema: $schema');
  }
}
